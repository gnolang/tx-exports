package game

import (
	"strconv"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

// ResultJSON is the result of a match among the last recentKept, for the
// game server and other clients: scores in milli-gems, players in seat
// order, each of "kind" "player", or "guest" or "bot" with "playerId" 0.
// "surrenderTeam" is the team that surrendered, -1 if none. An older result
// is in the MatchRecorded event of its transaction.
func ResultJSON(id uint64) string {
	match, ok := getResult(id)
	if !ok {
		if isRecorded(id) {
			panic("game: only the last " + strconv.Itoa(recentKept) + " results are kept; see the MatchRecorded event of this match")
		}
		panic("game: unknown match")
	}
	var rows []string
	for _, seat := range match.players {
		rows = append(rows, codec.Obj(
			codec.Field("playerId", codec.Uint(seat.playerID)),
			codec.Field("kind", codec.Str(seat.kind.String())),
			codec.Field("name", codec.Str(playerName(seat.playerID))),
			codec.Field("team", strconv.Itoa(seat.team)),
			codec.Field("race", strconv.Itoa(seat.race)),
			codec.Field("score", codec.Int(seat.score)),
			codec.Field("produced", codec.Int(seat.produced)),
			codec.Field("eloDelta", codec.Int(seat.eloDelta)),
			codec.Field("xp", codec.Int(seat.xp)),
		))
	}
	return codec.Obj(
		codec.Field("id", codec.Uint(match.id)),
		codec.Field("format", strconv.Itoa(match.format)),
		codec.Field("length", strconv.Itoa(match.length)),
		codec.Field("startAt", codec.Int(match.startAt)),
		codec.Field("endedAt", codec.Int(match.endedAt)),
		codec.Field("recordedAt", codec.Int(match.recordedAt)),
		codec.Field("winner", strconv.Itoa(match.winner)),
		codec.Field("surrenderTeam", strconv.Itoa(match.surrenderTeam)),
		codec.Field("ranked", codec.Bool(match.ranked)),
		codec.Field("proof", codec.Str(match.proof)),
		codec.Field("players", codec.Arr(rows)),
	)
}

// PlayerResultsJSON lists the last matches of a player, newest first, as
// their profile remembers them (lastKept at most).
func PlayerResultsJSON(playerID uint64) string {
	var rows []string
	for _, entry := range profileOf(playerID).lastMatches() {
		rows = append(rows, codec.Obj(
			codec.Field("id", codec.Uint(entry.id)),
			codec.Field("format", strconv.Itoa(entry.format)),
			codec.Field("length", strconv.Itoa(entry.length)),
			codec.Field("won", codec.Bool(entry.outcome == 1)),
			codec.Field("draw", codec.Bool(entry.outcome == 0)),
			codec.Field("ranked", codec.Bool(entry.ranked)),
			codec.Field("eloDelta", codec.Int(entry.eloDelta)),
			codec.Field("xp", codec.Int(entry.xp)),
		))
	}
	return codec.Arr(rows)
}

// ResultCount is the number of matches recorded.
func ResultCount() int64 {
	return resultCount
}

func playerName(id uint64) string {
	if id == 0 {
		return ""
	}
	if info, ok := players.Player(id); ok {
		return info.Name
	}
	return ""
}
