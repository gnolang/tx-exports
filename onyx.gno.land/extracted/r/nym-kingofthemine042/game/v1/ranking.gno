package game

import (
	"strconv"
	"strings"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// The rankings: the ranked players, those who
// signed in by email or with a wallet, by rating in each format and by
// experience. A player enters or moves in a ranking when the server records
// one of their matches: the rating of a format after a ranked match of that
// format, the level after any match. Guests and bots stay out, and a player
// who is no longer ranked leaves every ranking at their next match, or when
// the server carries experience to them.
//
// Each ranking is a packed map whose keys sort the best player first, so the
// position of a key is the rank. A player costs ~45 bytes in a ranking, where
// an AVL tree took ~2 KB.

const (
	numBoards  = numFormats + 1 // the rating of each format, then the level
	levelBoard = numFormats
	// maxRankingListed bounds the rows of one read.
	maxRankingListed = 50
	rankedOnPage     = 20
	// rankTop bounds the values a ranking sorts; ratings and experience stay far below.
	rankTop int64 = 1 << 62
	// rankSep separates the value and the player in a key of rankKey, and
	// rankIDAt is where the player starts.
	rankSep  = "/"
	rankIDAt = codec.IDKeyWidth + len(rankSep)
)

var boards [numBoards]packed.Map // rankKey(value, player) → ""

// rankKey sorts the highest value first, then the oldest player.
func rankKey(value int64, id uint64) string {
	if value > rankTop {
		value = rankTop
	} else if value < -rankTop {
		value = -rankTop
	}
	return codec.IDKey(uint64(rankTop-value)) + rankSep + codec.IDKey(id)
}

// rankedID is the player of a key of rankKey.
func rankedID(key string) uint64 {
	return codec.Atou(key[rankIDAt:])
}

// The value under which a player stands in a ranking is never stored: it
// is their rating in the format, or their experience, which change only
// with the matches this realm records, and move them in the rankings.

// move moves player id, of profile playerProfile, from value from to value
// to in board, or puts them there; the caller saves playerProfile.
func move(playerProfile *profile, id uint64, board int, from, to int64) {
	if playerProfile.in[board] {
		if from == to {
			return
		}
		boards[board].Remove(rankKey(from, id))
	}
	boards[board].Set(rankKey(to, id), "")
	playerProfile.in[board] = true
}

// leaveRankings takes player id, of profile playerProfile, out of every
// ranking: a player who can no longer stand in them, as a guest or a bot,
// or once the admin detached their wallet. xp is the experience under which
// they stand in the level ranking. The caller saves playerProfile.
func leaveRankings(playerProfile *profile, id uint64, xp int64) {
	for board := range boards {
		if playerProfile.in[board] {
			boards[board].Remove(rankKey(standing(id, board, xp), id))
			playerProfile.in[board] = false
		}
	}
}

// standing is the value under which player id stands in board, with
// experience xp.
func standing(id uint64, board int, xp int64) int64 {
	if board == levelBoard {
		return xp
	}
	return players.Elo(id, uint8(board))
}

// rankOf is the rank of player id, of profile playerProfile, in board; 0
// outside it.
func rankOf(playerProfile profile, id uint64, board int) int {
	if !playerProfile.in[board] {
		return 0
	}
	index, ok := boards[board].IndexOf(rankKey(standing(id, board, playerProfile.xp), id))
	if !ok {
		return 0
	}
	return index + 1
}

// RankingJSON lists ranking board from rank offset+1: board 0 ranks the
// rating in 1v1, 1 in 2v2, and 2 the level. It returns "total", the number
// of players in the ranking, and "players", limit of them at most (50), each
// with "rank" and the fields of playerFields.
func RankingJSON(board, offset, limit int) string {
	if board < 0 || board >= numBoards {
		panic("game: unknown ranking")
	}
	if offset < 0 {
		offset = 0
	}
	if limit > maxRankingListed {
		limit = maxRankingListed
	}
	var rows []string
	boards[board].IterateByOffset(offset, limit, func(key, _ string) bool {
		id := rankedID(key)
		rows = append(rows, codec.Obj(append([]string{codec.Field("rank", strconv.Itoa(offset+len(rows)+1))}, playerFields(id)...)...))
		return false
	})
	return codec.Obj(
		codec.Field("board", strconv.Itoa(board)),
		codec.Field("total", strconv.Itoa(boards[board].Size())),
		codec.Field("players", codec.Arr(rows)),
	)
}

// CardJSON is a player's card: "ranks", their
// rank in each board as in RankingJSON, 0 outside a ranking; "ranked",
// whether they can enter the rankings and choose a name and an avatar;
// "since", when the chain first saw them; then the fields of a row of
// RankingJSON.
func CardJSON(playerID uint64) string {
	playerProfile := profileOf(playerID)
	ranks := make([]string, numBoards)
	for board := range boards {
		ranks[board] = strconv.Itoa(rankOf(playerProfile, playerID, board))
	}
	info, _ := players.Player(playerID)
	fields := []string{
		codec.Field("ranks", codec.Arr(ranks)),
		codec.Field("ranked", codec.Bool(players.IsRanked(playerID))),
		codec.Field("since", codec.Int(info.CreatedAt)),
	}
	return codec.Obj(append(fields, playerFields(playerID)...)...)
}

// playerFields describe a player: "playerId", "name", "ratings" by format,
// "xp", "level", "levelXp", "nextLevelXp", "title", "frame", "avatar" (-1
// before they choose one), "race" (that of their last match, -1 before
// any), "matches" and "wins".
func playerFields(id uint64) []string {
	playerProfile := profileOf(id)
	level, into, next := progress(playerProfile.xp)
	ratings := make([]string, numFormats)
	for format := range ratings {
		ratings[format] = codec.Int(players.Elo(id, uint8(format)))
	}
	return []string{
		codec.Field("playerId", codec.Uint(id)),
		codec.Field("name", codec.Str(playerName(id))),
		codec.Field("ratings", codec.Arr(ratings)),
		codec.Field("xp", codec.Int(playerProfile.xp)),
		codec.Field("level", codec.Int(level)),
		codec.Field("levelXp", codec.Int(into)),
		codec.Field("nextLevelXp", codec.Int(next)),
		codec.Field("title", codec.Str(titleOf(level))),
		codec.Field("frame", codec.Str(frameOf(level))),
		codec.Field("avatar", strconv.Itoa(avatarOf(playerProfile))),
		codec.Field("race", strconv.Itoa(playerProfile.race-1)),
		codec.Field("matches", codec.Int(playerProfile.matches)),
		codec.Field("wins", codec.Int(playerProfile.wins)),
	}
}

func renderRanking() string {
	var page strings.Builder
	page.WriteString("# Ranking\n\n")
	page.WriteString("Players who signed in, by email or with a wallet, are ranked; guests and bots are not. A ranked match needs level 5 for every player.\n\n")
	for board := 0; board < numBoards; board++ {
		page.WriteString("## " + boardName(board) + "\n\n")
		if boards[board].Size() == 0 {
			page.WriteString("Nobody yet.\n\n")
			continue
		}
		page.WriteString(podium(board))
		if board == levelBoard {
			page.WriteString("| # | Player | Level | XP |\n|---|---|---|---|\n")
		} else {
			page.WriteString("| # | Player | Rating | Level |\n|---|---|---|---|\n")
		}
		rank := 0
		boards[board].IterateByOffset(0, rankedOnPage, func(key, _ string) bool {
			rank++
			id := rankedID(key)
			xp := profileOf(id).xp
			level := strconv.FormatInt(levelOf(xp), 10)
			row := "| " + strconv.Itoa(rank) + " | " + playerLink(id) + " | "
			if board == levelBoard {
				row += level + " | " + strconv.FormatInt(xp, 10)
			} else {
				row += strconv.FormatInt(players.Elo(id, uint8(board)), 10) + " | " + level
			}
			page.WriteString(row + " |\n")
			return false
		})
		page.WriteString("\n")
	}
	return page.String()
}

func boardName(board int) string {
	if board == levelBoard {
		return "Level"
	}
	return glossary.FormatName(board) + " rating"
}
