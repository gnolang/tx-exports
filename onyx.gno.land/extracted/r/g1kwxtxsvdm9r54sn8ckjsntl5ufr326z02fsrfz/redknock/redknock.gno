// Package redknock is the judge and the record for Redknock, a daily mining
// game. It hands out the day, replays every submitted tape with the rules
// package, refuses any run that does not replay to its claimed score, keeps
// a bounded leaderboard and renders it as a page.
//
// It holds no rules of its own: the rules are gno.land/p/.../engine and the
// bookkeeping is gno.land/p/.../board, both generated from Go that is tested
// in Go and in the browser build. Realm spec docs/foundations/04-realm.md.
package redknock

import (
	"chain"
	"chain/runtime"
	"time"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/board/v0"
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v0"
)

// SubmitRun replays a run and records it. day is the day the run was
// played (today, or yesterday for a run finished near midnight UTC), tape is
// its canonical input tape and claimed is the score the browser showed. It
// returns the run's rank on that day (1 is top) or 0 if it did not place.
//
// It panics, and so stores nothing, if the caller is not a user account,
// the day is closed, the tape is damaged or the score does not replay.
// Realm spec 4.2 and 4.10; workflow submit-run.
func SubmitRun(cur realm, day int, tape string, claimed int) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("redknock: submit from a user account")
	}
	return submit(caller.Address().String(), Today(), day, tape, claimed, runtime.ChainHeight())
}

// submit is SubmitRun after the caller check, with the clock passed in so
// tests can choose the day. Every refusal comes before the first write.
func submit(player string, today, day int, tape string, claimed int, height int64) int {
	if !board.Open(day, today) {
		panic("redknock: day closed")
	}
	res, err := engine.Replay(engine.DaySeed(day, engine.DaySalt), tape)
	if err != nil {
		code := 0
		if e, ok := err.(engine.Error); ok {
			code = e.Code()
		}
		panic(err.Error() + " (code " + num(code) + ")")
	}
	if res.Score != claimed {
		panic("redknock: forged run: claimed " + num(claimed) + ", replay " + num(res.Score))
	}

	// From here on the run is genuine; writes start.
	evictOld(today)
	if rank := rankOfTape(day, player, tape); rank > 0 {
		return rank // a resent transaction changes nothing
	}
	recordRun(player, day, res.Score)
	rank := placeRun(day, board.Entry{
		Player: player,
		Score:  res.Score,
		Ticks:  res.Ticks,
		Hash:   res.Hash,
		Rules:  engine.RulesVersion,
		Height: height,
		Tape:   tape,
	})
	if rank > 0 {
		chain.Emit("RunRecorded",
			"day", num(day), "player", player, "score", num(res.Score), "rank", num(rank))
	}
	return rank
}

// Version is the rules version this realm replays with. The client compares
// it with its own build before it offers to save a run.
func Version() int { return engine.RulesVersion }

// Today is the day number from the block time: whole days since 1 Jan 1970
// UTC. The browser clock never decides the day. Realm spec 4.4.
func Today() int { return board.DayOf(time.Now().Unix()) }

// DayInfoJSON is today's day, seed, rules version and closing time.
func DayInfoJSON() string {
	day := Today()
	return board.DayInfoJSON(day, engine.DaySeed(day, engine.DaySalt), engine.RulesVersion)
}

// LeaderboardJSON lists a day's ranked runs, best first.
func LeaderboardJSON(day int) string { return board.LeaderboardJSON(dayBoard(day)) }

// PlayerJSON is one address's record; all zeros for an address with no runs.
func PlayerJSON(addr string) string { return board.PlayerJSON(playerRecord(addr)) }

// RunInputs is the stored tape at a rank on a day, for ghost replays, or "".
func RunInputs(day, rank int) string {
	e, ok := entryAt(day, rank)
	if !ok {
		return ""
	}
	return e.Tape
}

func num(n int) string { return board.Itoa(int64(n)) }
