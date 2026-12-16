package game

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// The rankings: the ranked players, those who signed in by email or with a
// wallet, by rating in each format during the current season (seasons.gno),
// and by experience. A player enters or moves in a ranking when the server
// records one of their matches: the rating of a format after a ranked match
// of that format, the level after any match. Guests and bots stay out, and
// a player who is no longer ranked leaves the rankings of the current
// season at their next match, or when the server carries experience to
// them.
//
// Each ranking is a packed map whose keys sort the best player first, so
// the position of a key is the rank. A rating ranking keeps every season,
// the newest first: each key starts with its season (seasonKey), and the
// season's own key, which holds how many players stand in that season,
// sorts before them. The seasons gone thus stay as they ended. A player
// costs ~50 bytes in a ranking, where an AVL tree took ~2 KB.

const (
	numBoards  = numFormats + 1 // the rating of each format, then the level
	levelBoard = numFormats
	// maxRankingListed bounds the rows of one read.
	maxRankingListed = 50
	rankedOnPage     = 20
	// pastSeasonsListed bounds the links to the seasons gone on the ranking page.
	pastSeasonsListed = 12
	// rankTop bounds the values a ranking sorts; ratings and experience stay far below.
	rankTop int64 = 1 << 62
	// rankSep separates the value and the player in a key of rankKey.
	rankSep = "/"
)

// boards are the rankings: in a rating ranking, seasonKey(season) → the
// number of players in that season, and seasonKey(season)+rankKey(rating,
// player) → ""; in the level ranking, rankKey(xp, player) → "".
var boards [numBoards]packed.Map

// rankKey sorts the highest value first, then the oldest player.
func rankKey(value int64, id uint64) string {
	if value > rankTop {
		value = rankTop
	} else if value < -rankTop {
		value = -rankTop
	}
	return codec.IDKey(uint64(rankTop-value)) + rankSep + codec.IDKey(id)
}

// ratingKey is the key of player id at rating in a rating ranking of season
// number.
func ratingKey(number, rating int64, id uint64) string {
	return seasonKey(number) + rankKey(rating, id)
}

// rankedID is the player of a key of a ranking: its last digits.
func rankedID(key string) uint64 {
	return codec.Atou(key[len(key)-codec.IDKeyWidth:])
}

// rankedValue is the value under which a key of a ranking stands: a rating,
// or experience.
func rankedValue(key string) int64 {
	at := len(key) - 2*codec.IDKeyWidth - len(rankSep)
	return rankTop - int64(codec.Atou(key[at:at+codec.IDKeyWidth]))
}

// seasonSize is the number of players in rating ranking board during
// season number.
func seasonSize(board int, number int64) int {
	stored, ok := boards[board].Get(seasonKey(number))
	if !ok {
		return 0
	}
	return int(codec.Atou(stored))
}

func resizeSeason(board int, number int64, change int) {
	boards[board].Set(seasonKey(number), strconv.Itoa(seasonSize(board, number)+change))
}

// boardSize is the number of players in board, during season number for a
// rating ranking.
func boardSize(board int, number int64) int {
	if board == levelBoard {
		return boards[levelBoard].Size()
	}
	return seasonSize(board, number)
}

// A player's rating in a season and their experience change only with the
// matches this realm records, which move them in the rankings: their
// profile notes whether they stand in each ranking, and the value they
// stand under.

// moveRating moves player id, of profile playerProfile, to rating in the
// rating ranking of format during the season of their profile, or puts them
// there; the caller saves playerProfile.
func moveRating(playerProfile *profile, id uint64, format int, rating int64) {
	number := playerProfile.season - 1
	if playerProfile.in[format] {
		if playerProfile.ratings[format] == rating {
			return
		}
		boards[format].Remove(ratingKey(number, playerProfile.ratings[format], id))
	} else {
		resizeSeason(format, number, 1)
	}
	boards[format].Set(ratingKey(number, rating, id), "")
	playerProfile.ratings[format] = rating
	playerProfile.in[format] = true
}

// moveLevel moves player id, of profile playerProfile, from experience from
// to experience to in the level ranking, or puts them there; the caller
// saves playerProfile.
func moveLevel(playerProfile *profile, id uint64, from, to int64) {
	if playerProfile.in[levelBoard] {
		if from == to {
			return
		}
		boards[levelBoard].Remove(rankKey(from, id))
	}
	boards[levelBoard].Set(rankKey(to, id), "")
	playerProfile.in[levelBoard] = true
}

// leaveRankings takes player id, of profile playerProfile, out of the level
// ranking and the rating rankings of season number, the current one: a
// player who can no longer stand in them, as a guest or a bot, or once the
// admin detached their wallet. The seasons gone stay as they ended. xp is
// the experience under which they stand in the level ranking. The caller
// saves playerProfile.
func leaveRankings(playerProfile *profile, id uint64, xp, number int64) {
	if playerProfile.in[levelBoard] {
		boards[levelBoard].Remove(rankKey(xp, id))
		playerProfile.in[levelBoard] = false
	}
	if playerProfile.season != number+1 {
		return
	}
	for format := 0; format < numFormats; format++ {
		if playerProfile.in[format] {
			boards[format].Remove(ratingKey(number, playerProfile.ratings[format], id))
			resizeSeason(format, number, -1)
			playerProfile.in[format] = false
		}
	}
}

// rankOf is the rank of player id, of profile playerProfile, in board,
// during season number for a rating ranking; 0 outside it.
func rankOf(playerProfile profile, id uint64, board int, number int64) int {
	if !playerProfile.in[board] {
		return 0
	}
	if board == levelBoard {
		index, ok := boards[board].IndexOf(rankKey(playerProfile.xp, id))
		if !ok {
			return 0
		}
		return index + 1
	}
	if playerProfile.season != number+1 {
		return 0
	}
	return seasonRank(board, number, playerProfile.ratings[board], id)
}

// eachRanked calls visit with the players of board from rank offset+1,
// limit of them at most, during season number for a rating ranking: their
// rank, their id, and the value they stand under.
func eachRanked(board int, number int64, offset, limit int, visit func(rank int, id uint64, value int64)) {
	if offset < 0 {
		offset = 0
	}
	first := offset
	if board != levelBoard {
		size := seasonSize(board, number)
		if offset >= size {
			return
		}
		if limit > size-offset {
			limit = size - offset
		}
		head, _ := boards[board].IndexOf(seasonKey(number))
		first = head + 1 + offset
	}
	rank := offset
	boards[board].IterateByOffset(first, limit, func(key, _ string) bool {
		rank++
		visit(rank, rankedID(key), rankedValue(key))
		return false
	})
}

// RankingJSON lists ranking board from rank offset+1: board 0 ranks the
// rating in 1v1 during the current season, 1 in 2v2, and 2 the level. It
// returns "board", "season", the season running (0 for the preseason),
// "total", the number of players in the ranking, and "players", limit of
// them at most (50), each with "rank", "value", the rating or the
// experience they stand under, and the fields of playerFields.
func RankingJSON(board, offset, limit int) string {
	if board < 0 || board >= numBoards {
		panic("game: unknown ranking")
	}
	return rankingJSON(board, currentSeason().number, offset, limit)
}

// SeasonRankingJSON lists the rating ranking of format during season
// number, the current one or one gone, as RankingJSON does: in a season
// gone, "value" is the rating each player ended it with.
func SeasonRankingJSON(number int64, format, offset, limit int) string {
	if format < 0 || format >= numFormats {
		panic("game: unknown format")
	}
	if number < 0 || number > currentSeason().number {
		panic("game: unknown season")
	}
	return rankingJSON(format, number, offset, limit)
}

func rankingJSON(board int, number int64, offset, limit int) string {
	if limit > maxRankingListed {
		limit = maxRankingListed
	}
	running := currentSeason().number
	var rows []string
	eachRanked(board, number, offset, limit, func(rank int, id uint64, value int64) {
		fields := []string{codec.Field("rank", strconv.Itoa(rank)), codec.Field("value", codec.Int(value))}
		rows = append(rows, codec.Obj(append(fields, playerFields(id, running)...)...))
	})
	return codec.Obj(
		codec.Field("board", strconv.Itoa(board)),
		codec.Field("season", codec.Int(number)),
		codec.Field("total", strconv.Itoa(boardSize(board, number))),
		codec.Field("players", codec.Arr(rows)),
	)
}

// CardJSON is a player's card: "season", the season running; "ranks",
// their rank in each board as in RankingJSON, 0 outside a ranking;
// "ranked", whether they can enter the rankings and choose a name and an
// avatar; "since", when the chain first saw them; then the fields of a row
// of RankingJSON.
func CardJSON(playerID uint64) string {
	playerProfile := profileOf(playerID)
	number := currentSeason().number
	ranks := make([]string, numBoards)
	for board := range boards {
		ranks[board] = strconv.Itoa(rankOf(playerProfile, playerID, board, number))
	}
	info, _ := players.Player(playerID)
	fields := []string{
		codec.Field("season", codec.Int(number)),
		codec.Field("ranks", codec.Arr(ranks)),
		codec.Field("ranked", codec.Bool(players.IsRanked(playerID))),
		codec.Field("since", codec.Int(info.CreatedAt)),
	}
	return codec.Obj(append(fields, playerFields(playerID, number)...)...)
}

// playerFields describe a player during season number: "playerId", "name",
// "ratings" in that season by format, "allTimeRatings" by format, as
// r/players keeps them across the seasons, "xp", "level", "levelXp",
// "nextLevelXp", "title", "frame", "avatar" (-1 before they choose one),
// "race" (that of their last match, -1 before any), "matches" and "wins".
func playerFields(id uint64, number int64) []string {
	playerProfile := profileOf(id)
	level, into, next := progress(playerProfile.xp)
	ratings := make([]string, numFormats)
	allTime := make([]string, numFormats)
	for format := range ratings {
		ratings[format] = codec.Int(playerProfile.seasonRating(format, number))
		allTime[format] = codec.Int(players.Elo(id, uint8(format)))
	}
	return []string{
		codec.Field("playerId", codec.Uint(id)),
		codec.Field("name", codec.Str(playerName(id))),
		codec.Field("ratings", codec.Arr(ratings)),
		codec.Field("allTimeRatings", codec.Arr(allTime)),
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

// renderRanking shows the rankings during season number: the season
// running, with the level ranking and links to the seasons gone, or a
// season gone, as it ended.
func renderRanking(number int64) string {
	running := currentSeason()
	current := number == running.number
	var page strings.Builder
	if current {
		page.WriteString("# Ranking\n\n")
		page.WriteString("Players who signed in, by email or with a wallet, are ranked; guests and bots are not. A ranked match needs level 5 for every player.\n\n")
		page.WriteString(seasonLine(running) + "\n\n")
	} else {
		page.WriteString("# " + seasonName(number) + " ranking\n\n")
		page.WriteString("How " + seasonName(number) + " ended. [See the current ranking](:ranking)\n\n")
	}
	for board := 0; board < numBoards; board++ {
		if board == levelBoard && !current {
			break
		}
		page.WriteString("## " + boardName(board) + "\n\n")
		if boardSize(board, number) == 0 {
			page.WriteString("Nobody yet.\n\n")
			continue
		}
		page.WriteString(podium(board, number))
		if board == levelBoard {
			page.WriteString("| # | Player | Level | XP |\n|---|---|---|---|\n")
		} else {
			page.WriteString("| # | Player | Rating | Level |\n|---|---|---|---|\n")
		}
		eachRanked(board, number, 0, rankedOnPage, func(rank int, id uint64, value int64) {
			row := "| " + strconv.Itoa(rank) + " | " + playerLink(id) + " | "
			if board == levelBoard {
				row += strconv.FormatInt(levelOf(value), 10) + " | " + strconv.FormatInt(value, 10)
			} else {
				row += strconv.FormatInt(value, 10) + " | " + strconv.FormatInt(levelOf(profileOf(id).xp), 10)
			}
			page.WriteString(row + " |\n")
		})
		page.WriteString("\n")
	}
	if current && running.number > 0 {
		page.WriteString(pastSeasons(running.number))
	}
	return page.String()
}

// seasonLine says which season is running, since when and until when.
func seasonLine(running season) string {
	line := "**" + seasonName(running.number) + "**"
	switch {
	case running.number == 0 && running.end == 0:
		line += ": ranked matches count here until the first season starts. It is not scheduled yet."
	case running.number == 0:
		line += " until " + dateOf(running.end) + ", when " + seasonName(1) + " starts."
	case running.end == 0:
		line += " since " + dateOf(running.start) + ". Its end is not scheduled yet."
	default:
		line += ": " + dateOf(running.start) + " to " + dateOf(running.end) + "."
	}
	return line + " Every player starts a season at " + strconv.FormatInt(seasonStartRating, 10) + "."
}

// pastSeasons links to the seasons gone before season running, the newest
// first, pastSeasonsListed at most.
func pastSeasons(running int64) string {
	var links []string
	for number := running - 1; number >= 0 && len(links) < pastSeasonsListed; number-- {
		links = append(links, "["+seasonName(number)+"](:ranking?season="+strconv.FormatInt(number, 10)+")")
	}
	return "## Seasons gone\n\n" + strings.Join(links, " · ") + "\n"
}

// dateOf writes Unix seconds as a date and time in UTC.
func dateOf(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006 15:04 UTC")
}

func boardName(board int) string {
	if board == levelBoard {
		return "Level"
	}
	return glossary.FormatName(board) + " rating"
}
