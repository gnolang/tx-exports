package game

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// Seasons: the ratings of the rankings start again at each season, every
// player at seasonStartRating, and the rankings of the seasons gone stay as
// they ended. Until the admin schedules the first season, ranked matches
// count for the preseason, season 0.
//
// A season ends when the next one starts. The admin schedules the next
// start (ScheduleSeason), and may give the seasons a length, so that each
// one after it starts by itself that long after the one before. The season
// of a match is the one running when its result reaches the chain: nothing
// is written when a season changes, and a player's season rating starts
// again at their first ranked match of the new season.
//
// r/players keeps each player's all-time rating (players.Elo), which every
// ranked match moves as before; the rating of the current season lives in
// the player's profile (levels.gno). Each player's ratings in the seasons
// gone stay too, with the rank each season's ranking kept (SeasonsJSON).

const (
	// seasonStartRating is the rating every player starts a season with.
	seasonStartRating = players.DefaultElo
	// maxSeason is the last season: a season number fits in seasonWidth
	// digits, plus one in a profile.
	maxSeason   int64 = 999_998
	seasonWidth       = 6
	// maxSeasonDays bounds the length of the seasons, and maxScheduleAhead
	// how far ahead a season can be scheduled: a start in milliseconds
	// instead of seconds is refused.
	maxSeasonDays          = 366
	secondsPerDay    int64 = 24 * 60 * 60
	maxScheduleAhead int64 = maxSeasonDays * secondsPerDay
	// maxSeasonsListed bounds the seasons of a player in one read.
	maxSeasonsListed = 50
	// entryWidth is the width of a season played (encodeEntry): the
	// season, then for each format whether the player stood in its ranking
	// (1 or 0) and their rating.
	entryWidth = seasonWidth + numFormats*(1+ratingWidth)
)

var (
	seasonNumber int64 // the season running when the schedule last changed: 0, the preseason, at first
	seasonStart  int64 // its start, in Unix seconds; 0 for the preseason
	nextStart    int64 // the start of the season after it; 0 while none is scheduled
	seasonLength int64 // the length of each season from nextStart on, in seconds; 0: none follows by itself
)

// clock is the chain's time, in Unix seconds. It is a variable so that the
// tests can set the time; nothing else changes it.
var clock = func() int64 { return time.Now().Unix() }

// adminKey reads the admin of r/players, who schedules the seasons. It is a
// variable so that the tests can name an admin: in gno test, r/players has
// no deployer. Nothing else changes it.
var adminKey = func() address { return players.Admin() }

// season is a season: its number, its start (0 for the preseason) and its
// end (0 while the next season is not scheduled), in Unix seconds.
type season struct {
	number, start, end int64
}

// seasonAt is the season running at t, in Unix seconds.
func seasonAt(t int64) season {
	if nextStart == 0 || t < nextStart {
		return season{seasonNumber, seasonStart, nextStart}
	}
	if seasonLength == 0 {
		return season{seasonNumber + 1, nextStart, 0}
	}
	gone := (t - nextStart) / seasonLength
	if seasonNumber+1+gone > maxSeason {
		gone = maxSeason - seasonNumber - 1
	}
	start := nextStart + gone*seasonLength
	return season{seasonNumber + 1 + gone, start, start + seasonLength}
}

// currentSeason is the season running now.
func currentSeason() season {
	return seasonAt(clock())
}

// ScheduleSeason sets when the next season starts: startAt, in Unix
// seconds, in the future and within maxSeasonDays days. The season running
// ends then. With lengthDays above 0, each season after it starts
// lengthDays days after the one before, until the admin schedules again;
// with 0, the season after it waits for another call. startAt 0, with
// lengthDays 0, cancels what was scheduled: the running season goes on.
// Only the admin of r/players can call it.
func ScheduleSeason(cur realm, startAt, lengthDays int64) {
	if admin := adminKey(); admin == "" || cur.Previous().Address() != admin {
		panic("game: only the admin schedules the seasons")
	}
	now := clock()
	if startAt == 0 {
		if lengthDays != 0 {
			panic("game: a length needs a start")
		}
	} else if startAt <= now || startAt > now+maxScheduleAhead {
		panic("game: a season starts in the future, within " + strconv.Itoa(maxSeasonDays) + " days")
	}
	if lengthDays < 0 || lengthDays > maxSeasonDays {
		panic("game: a season length is from 0 to " + strconv.Itoa(maxSeasonDays) + " days")
	}
	running := seasonAt(now)
	if startAt != 0 && running.number >= maxSeason {
		panic("game: no season after the last one")
	}
	seasonNumber, seasonStart = running.number, running.start
	nextStart, seasonLength = startAt, lengthDays*secondsPerDay
	chain.Emit(
		"SeasonScheduled",
		"season", strconv.FormatInt(running.number+1, 10),
		"start", strconv.FormatInt(startAt, 10),
		"lengthDays", strconv.FormatInt(lengthDays, 10),
	)
}

// SeasonJSON is the season running now: "season", its number (0 for the
// preseason), "start" (0 for the preseason) and "end" (0 while the next
// season is not scheduled) in Unix seconds, and "lengthDays", the length of
// the seasons that start by themselves (0 when none does).
func SeasonJSON() string {
	running := currentSeason()
	return codec.Obj(
		codec.Field("season", codec.Int(running.number)),
		codec.Field("start", codec.Int(running.start)),
		codec.Field("end", codec.Int(running.end)),
		codec.Field("lengthDays", codec.Int(seasonLength/secondsPerDay)),
	)
}

// seasonKey starts the keys of a season in a rating board: the newest
// season sorts first, so that reading a rank in it reads no older page.
// The key alone holds the number of players in the season's board, and
// sorts before them (seasonSize).
func seasonKey(number int64) string {
	return codec.Pad(maxSeason-number, seasonWidth)
}

// seasonsPlayed keeps the seasons gone each player played ranked, newest
// first: their ratings when they started another season, which are the
// ratings they ended the old one with.
var seasonsPlayed packed.Map // codec.IDKey(player) → entries of entryWidth characters (encodeEntry)

// seasonEntry is a season a player played ranked: its number, their rating
// in each format, and whether they stand in the season's ranking of that
// format.
type seasonEntry struct {
	number  int64
	ratings [numFormats]int64
	in      [numFormats]bool
}

// entry is the season of profile p's ratings.
func (p profile) entry() seasonEntry {
	played := seasonEntry{number: p.season - 1, ratings: p.ratings}
	for format := range played.in {
		played.in[format] = p.in[format]
	}
	return played
}

func encodeEntry(played seasonEntry) string {
	encoded := codec.Pad(played.number, seasonWidth)
	for format, rating := range played.ratings {
		if played.in[format] {
			encoded += "1"
		} else {
			encoded += "0"
		}
		encoded += codec.Pad(rating+ratingBase, ratingWidth)
	}
	return encoded
}

// decodeEntry reads encodeEntry; this realm wrote it.
func decodeEntry(encoded string) seasonEntry {
	played := seasonEntry{number: int64(codec.Atou(encoded[:seasonWidth]))}
	for format := range played.ratings {
		at := seasonWidth + format*(1+ratingWidth)
		played.in[format] = encoded[at] == '1'
		played.ratings[format] = int64(codec.Atou(encoded[at+1:at+1+ratingWidth])) - ratingBase
	}
	return played
}

// fileSeason adds a season gone to those player id played.
func fileSeason(id uint64, played seasonEntry) {
	stored, _ := seasonsPlayed.Get(codec.IDKey(id))
	seasonsPlayed.Set(codec.IDKey(id), encodeEntry(played)+stored)
}

// seasonsOf lists the seasons player id, of profile playerProfile, played
// ranked, newest first, limit at most: the season of their profile, which
// may be the one running, then the seasons gone.
func seasonsOf(id uint64, playerProfile profile, limit int) []seasonEntry {
	var out []seasonEntry
	if playerProfile.season != 0 && limit > 0 {
		out = append(out, playerProfile.entry())
	}
	stored, _ := seasonsPlayed.Get(codec.IDKey(id))
	for at := 0; at+entryWidth <= len(stored) && len(out) < limit; at += entryWidth {
		out = append(out, decodeEntry(stored[at:at+entryWidth]))
	}
	return out
}

// seasonRank is the rank of player id at rating in the ranking of format
// during season number; 0 when they do not stand there.
func seasonRank(format int, number, rating int64, id uint64) int {
	index, ok := boards[format].IndexOf(ratingKey(number, rating, id))
	head, found := boards[format].IndexOf(seasonKey(number))
	if !ok || !found {
		return 0
	}
	return index - head
}

// SeasonsJSON lists the seasons a player played ranked, newest first, the
// season running included, maxSeasonsListed at most: each with "season",
// "ratings" by format, the rating they ended it with or hold in the season
// running, and "ranks", their rank in the ranking of each format during
// that season, 0 where they do not stand.
func SeasonsJSON(playerID uint64) string {
	var rows []string
	for _, played := range seasonsOf(playerID, profileOf(playerID), maxSeasonsListed) {
		ratings := make([]string, numFormats)
		ranks := make([]string, numFormats)
		for format := range ratings {
			ratings[format] = codec.Int(played.ratings[format])
			rank := 0
			if played.in[format] {
				rank = seasonRank(format, played.number, played.ratings[format], playerID)
			}
			ranks[format] = strconv.Itoa(rank)
		}
		rows = append(rows, codec.Obj(
			codec.Field("season", codec.Int(played.number)),
			codec.Field("ratings", codec.Arr(ratings)),
			codec.Field("ranks", codec.Arr(ranks)),
		))
	}
	return codec.Arr(rows)
}

// seasonName is "Season N", or "Preseason" for season 0.
func seasonName(number int64) string {
	if number == 0 {
		return "Preseason"
	}
	return "Season " + strconv.FormatInt(number, 10)
}
