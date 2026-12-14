package game

import (
	"chain"
	"strconv"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// Experience and levels. The game server counts
// the experience of each match, as it referees the match, and sends it with
// the result; this realm adds it up. A level costs 50 XP more than the one
// before up to level 10, then 500 XP each, with no last level. The game
// server unlocks races and heroes by level; a ranked match needs level 5.

const (
	xpStep       = 50 // the XP a level costs more than the one before…
	xpStepLevels = 10 // …up to this level; then every level costs xpStep × xpStepLevels
)

// lastKept is how many of a player's matches their profile remembers.
const lastKept = 5

// maxXP is the most experience a profile holds, in its xpWidth digits, and
// maxCount the most matches or wins, in theirs. A count that reaches its
// most stays there: a profile that no longer fits its widths could not be
// saved, and every later result of the player would fail.
const (
	maxXP    int64 = 999_999_999_999
	maxCount int64 = 99_999_999
)

// profile is a player's profile as this realm reads it; the state keeps it
// encoded (encodeProfile), and saveProfile writes it back after a change.
type profile struct {
	xp      int64
	matches int64
	wins    int64
	avatar  int               // the avatar chosen, plus one; 0 before any (avatars.gno)
	race    int               // the race of the last match, plus one; 0 before any
	season  int64             // the season of ratings, plus one; 0 before any ranked match (seasons.gno)
	ratings [numFormats]int64 // the ratings of that season, by format
	in      [numBoards]bool   // whether the player stands in each ranking: a rating ranking of their season (ranking.gno)
	last    string            // the last matches, newest first, lastWidth characters each (remember)
}

// profiles are packed: a profile costs its ~190 characters, not the objects
// of a struct and its arrays.
var profiles packed.Map // codec.IDKey(player) → the profile (encodeProfile)

// A profile is written in fixed widths, so that reading it needs no loop
// over its characters (each costs ~4,400 gas on chain): its xp, matches,
// wins, avatar, race, season and the season's ratings, in the widths below,
// whether the player stands in each ranking (one character per ranking, 1
// or 0), then the last matches.
// Each field starts where the one before ends: change a width, and the
// reads follow.
const (
	xpWidth      = 12
	matchesWidth = 8
	winsWidth    = 8
	avatarWidth  = 2
	raceWidth    = 1
	ratingWidth  = 7 // a rating plus ratingBase, as r/players writes it

	xpAt          = 0
	matchesAt     = xpAt + xpWidth
	winsAt        = matchesAt + matchesWidth
	avatarAt      = winsAt + winsWidth
	raceAt        = avatarAt + avatarWidth
	seasonFieldAt = raceAt + raceWidth
	ratingsAt     = seasonFieldAt + seasonWidth
	inAt          = ratingsAt + numFormats*ratingWidth // one character per ranking
	profileHead   = inAt + numBoards                   // the last matches follow

	// ratingBase is what a rating adds in a profile, so that it needs no sign.
	ratingBase int64 = 1_000_000
)

// A last match is written in fixed widths too: its id, then its format, its
// length, its outcome (2 for a win, 1 for a draw, 0 for a loss) and whether
// it was ranked (1 or 0), one digit each, then the rating change plus
// deltaBase, and the experience.
const (
	lastIDWidth    = 12
	lastDeltaWidth = 4
	lastXPWidth    = 10

	lastIDAt      = 0
	lastFormatAt  = lastIDAt + lastIDWidth
	lastLengthAt  = lastFormatAt + 1
	lastOutcomeAt = lastLengthAt + 1
	lastRankedAt  = lastOutcomeAt + 1
	lastDeltaAt   = lastRankedAt + 1
	lastXPAt      = lastDeltaAt + lastDeltaWidth
	lastWidth     = lastXPAt + lastXPWidth

	deltaBase int64 = 5000
)

func encodeProfile(playerProfile profile) string {
	encoded := codec.Pad(playerProfile.xp, xpWidth) + codec.Pad(playerProfile.matches, matchesWidth) + codec.Pad(playerProfile.wins, winsWidth) +
		codec.Pad(int64(playerProfile.avatar), avatarWidth) + codec.Pad(int64(playerProfile.race), raceWidth) +
		codec.Pad(playerProfile.season, seasonWidth)
	for _, rating := range playerProfile.ratings {
		encoded += codec.Pad(rating+ratingBase, ratingWidth)
	}
	for board := 0; board < numBoards; board++ {
		if playerProfile.in[board] {
			encoded += "1"
		} else {
			encoded += "0"
		}
	}
	return encoded + playerProfile.last
}

// decodeProfile reads encodeProfile; this realm wrote it.
func decodeProfile(encoded string) profile {
	playerProfile := profile{
		xp:      int64(codec.Atou(encoded[xpAt:matchesAt])),
		matches: int64(codec.Atou(encoded[matchesAt:winsAt])),
		wins:    int64(codec.Atou(encoded[winsAt:avatarAt])),
		avatar:  int(codec.Atou(encoded[avatarAt:raceAt])),
		race:    int(codec.Atou(encoded[raceAt:seasonFieldAt])),
		season:  int64(codec.Atou(encoded[seasonFieldAt:ratingsAt])),
		last:    encoded[profileHead:],
	}
	for format := range playerProfile.ratings {
		at := ratingsAt + format*ratingWidth
		playerProfile.ratings[format] = int64(codec.Atou(encoded[at:at+ratingWidth])) - ratingBase
	}
	for board := 0; board < numBoards; board++ {
		playerProfile.in[board] = encoded[inAt+board] == '1'
	}
	return playerProfile
}

// seasonRating is the rating of profile p in format during season number:
// seasonStartRating before their first ranked match of that season.
func (p profile) seasonRating(format int, number int64) int64 {
	if p.season != number+1 {
		return seasonStartRating
	}
	return p.ratings[format]
}

// joinSeason makes season number the season of the ratings of player id,
// of profile p: at their first ranked match of a season, the season their
// profile held goes to their seasons played (fileSeason), and every rating
// starts again at seasonStartRating, out of the season's rankings. Their
// places in the rankings of an older season stay where that season ended.
// The caller saves p.
func (p *profile) joinSeason(id uint64, number int64) {
	if p.season == number+1 {
		return
	}
	if p.season != 0 {
		fileSeason(id, p.entry())
	}
	p.season = number + 1
	for format := range p.ratings {
		p.ratings[format] = seasonStartRating
		p.in[format] = false
	}
}

// profileOf returns a player's profile, empty for a player who never played.
func profileOf(id uint64) profile {
	if encoded, ok := profiles.Get(codec.IDKey(id)); ok {
		return decodeProfile(encoded)
	}
	return profile{}
}

func saveProfile(id uint64, playerProfile profile) {
	profiles.Set(codec.IDKey(id), encodeProfile(playerProfile))
}

// gain adds a match to profile p: the experience xp the game server counted,
// and the win.
func (p *profile) gain(xp int64, won bool) {
	p.addXP(xp)
	p.matches = upTo(p.matches+1, maxCount)
	if won {
		p.wins = upTo(p.wins+1, maxCount)
	}
}

// addXP adds experience, up to maxXP. Each addition is maxSeatXP at most,
// so the sum never overflows.
func (p *profile) addXP(xp int64) {
	p.xp = upTo(p.xp+xp, maxXP)
}

// upTo is value, or limit if value is above it.
func upTo(value, limit int64) int64 {
	if value > limit {
		return limit
	}
	return value
}

// remember notes match in the player's last matches, and the race they
// held.
func (p *profile) remember(match *result, seat resultPlayer) {
	outcome := "0"
	switch {
	case match.winner < 0:
		outcome = "1"
	case match.winner == seat.team:
		outcome = "2"
	}
	ranked := "0"
	if match.ranked {
		ranked = "1"
	}
	entry := codec.Pad(int64(match.id), lastIDWidth) + strconv.Itoa(match.format) + strconv.Itoa(match.length) + outcome + ranked +
		codec.Pad(seat.eloDelta+deltaBase, lastDeltaWidth) + codec.Pad(seat.xp, lastXPWidth)
	p.last = entry + p.last
	if len(p.last) > lastKept*lastWidth {
		p.last = p.last[:lastKept*lastWidth]
	}
	p.race = seat.race + 1
}

// lastMatch is an entry of a profile's last matches.
type lastMatch struct {
	id             uint64
	format, length int
	outcome        int // 1 for a win, 0 for a draw, -1 for a loss
	eloDelta, xp   int64
	ranked         bool
}

// lastMatches decodes the last matches of profile p, newest first.
func (p profile) lastMatches() []lastMatch {
	var out []lastMatch
	for at := 0; at+lastWidth <= len(p.last); at += lastWidth {
		entry := p.last[at : at+lastWidth]
		out = append(out, lastMatch{
			id:       codec.Atou(entry[lastIDAt:lastFormatAt]),
			format:   int(entry[lastFormatAt] - '0'),
			length:   int(entry[lastLengthAt] - '0'),
			outcome:  int(entry[lastOutcomeAt]-'0') - 1,
			ranked:   entry[lastRankedAt] == '1',
			eloDelta: int64(codec.Atou(entry[lastDeltaAt:lastXPAt])) - deltaBase,
			xp:       int64(codec.Atou(entry[lastXPAt:lastWidth])),
		})
	}
	return out
}

// CarryXP adds to the player of addr the experience they gained off
// chain: as a guest, and in the matches that are not
// ranked, which stay on the game server. The server sends it with the
// player's next ranked result, or before they save their card. Only the
// server key can call it. An address the chain has never seen becomes a
// player. The experience stops at maxXP.
func CarryXP(cur realm, addr address, xp int64) {
	assertServer(cur, "game: only the game server carries experience")
	if xp <= 0 || xp > maxSeatXP {
		panic("game: invalid experience")
	}
	if !addr.IsValid() {
		panic("game: invalid address")
	}
	id := players.PlayerOf(cross(cur), addr)
	playerProfile := profileOf(id)
	xpBefore := playerProfile.xp
	playerProfile.addXP(xp)
	if players.IsRanked(id) {
		moveLevel(&playerProfile, id, xpBefore, playerProfile.xp)
	} else {
		leaveRankings(&playerProfile, id, xpBefore, currentSeason().number)
	}
	saveProfile(id, playerProfile)
	chain.Emit(
		"ExperienceCarried",
		"id", strconv.FormatUint(id, 10),
		"xp", strconv.FormatInt(xp, 10),
	)
}

// levelOf is the level reached with xp experience.
func levelOf(xp int64) int64 {
	level, _, _ := progress(xp)
	return level
}

// progress returns the level reached with xp experience, the experience
// gained within that level, and what the next level costs. The game server
// uses the same curve (apps/server/src/game/xp.ts): change both together.
func progress(xp int64) (level, into, next int64) {
	level = 1
	for level < xpStepLevels {
		need := xpStep * level
		if xp < need {
			return level, xp, need
		}
		xp -= need
		level++
	}
	need := int64(xpStep * xpStepLevels)
	return level + xp/need, xp % need, need
}

// titleOf is the title a level earns: none before level 10.
func titleOf(level int64) string {
	switch {
	case level >= 100:
		return "Mountain King"
	case level >= 50:
		return "Gem Baron"
	case level >= 25:
		return "Gem Hunter"
	case level >= 10:
		return "Tunneler"
	}
	return ""
}

// frameOf is the frame around the level: bronze from level 10, silver from
// 25, gold from 50, crystal from 100.
func frameOf(level int64) string {
	switch {
	case level >= 100:
		return "crystal"
	case level >= 50:
		return "gold"
	case level >= 25:
		return "silver"
	case level >= 10:
		return "bronze"
	}
	return ""
}

// ProfileJSON is a player's experience and level: "xp" in all, "level",
// "levelXp" gained within the level, "nextLevelXp" the level costs, "title"
// and "frame". A player who never played is at level 1.
func ProfileJSON(playerID uint64) string {
	playerProfile := profileOf(playerID)
	level, into, next := progress(playerProfile.xp)
	return codec.Obj(
		codec.Field("playerId", codec.Uint(playerID)),
		codec.Field("xp", codec.Int(playerProfile.xp)),
		codec.Field("level", codec.Int(level)),
		codec.Field("levelXp", codec.Int(into)),
		codec.Field("nextLevelXp", codec.Int(next)),
		codec.Field("title", codec.Str(titleOf(level))),
		codec.Field("frame", codec.Str(frameOf(level))),
	)
}

func levelText(id uint64) string {
	level := levelOf(profileOf(id).xp)
	text := "Level " + strconv.FormatInt(level, 10)
	if title := titleOf(level); title != "" {
		text += " · " + title
	}
	return text
}
