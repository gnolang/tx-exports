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
	refuse(err)
	return record(player, today, day, tape, claimed, res, height)
}

// refuse panics with a tape or replay error and its stable code.
func refuse(err error) {
	if err == nil {
		return
	}
	code := 0
	if e, ok := err.(engine.Error); ok {
		code = e.Code()
	}
	panic(err.Error() + " (code " + num(code) + ")")
}

// record checks the claimed score against a verified replay and stores the
// run. The forged-run refusal is its only panic and comes before any write.
func record(player string, today, day int, tape string, claimed int, res engine.Result, height int64) int {
	if res.Score != claimed {
		panic("redknock: forged run: claimed " + num(claimed) + ", replay " + num(res.Score))
	}

	// From here on the run is genuine; writes start.
	evictOld(today)
	expireWaiting(today)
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

// partTicks is how many ticks the first part of a two-part save checks.
// Half of a full run, so each part of the heaviest run stays well below the
// block gas limit. Realm spec 4.12.
const partTicks = engine.RunTicks / 2

// PartTicks is how many ticks a single SubmitRun is meant for: the client
// saves a longer run in two parts, StartRun then FinishRun.
func PartTicks() int { return partTicks }

// StartRun is the first of two transactions that save a long run. It checks
// the caller, the day and the whole tape, replays the first PartTicks ticks
// and keeps that checked state for the caller, replacing any run the caller
// already had waiting. It returns -1 when the run waits for FinishRun. A
// tape of PartTicks ticks or fewer is checked and recorded at once, as
// SubmitRun does, and its rank (0 if it did not place) is returned.
//
// It panics, and so stores nothing, on the same refusals as SubmitRun, and
// when MaxWaiting runs are already waiting. Realm spec 4.12.
func StartRun(cur realm, day int, tape string, claimed int) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("redknock: submit from a user account")
	}
	return start(caller.Address().String(), Today(), day, tape, claimed, runtime.ChainHeight())
}

// start is StartRun after the caller check, with the clock passed in.
func start(player string, today, day int, tape string, claimed int, height int64) int {
	if !board.Open(day, today) {
		panic("redknock: day closed")
	}
	c, err := engine.StartCheck(engine.DaySeed(day, engine.DaySalt), tape)
	refuse(err)
	if c.Ticks() <= partTicks {
		res, err := c.Finish(tape)
		refuse(err)
		return record(player, today, day, tape, claimed, res, height)
	}
	if rank := rankOfTape(day, player, tape); rank > 0 {
		return rank // already recorded: nothing to wait for
	}
	refuse(c.Advance(tape, partTicks))

	// The first part replayed; writes start.
	evictOld(today)
	expireWaiting(today)
	if waitingFor(player) == nil && waitingCount() >= MaxWaiting {
		panic("redknock: too many runs waiting, try again soon")
	}
	keepWaiting(player, &waitingRun{Day: day, Tape: tape, Claimed: claimed, Height: height, Check: c})
	chain.Emit("RunStarted", "day", num(day), "player", player, "upTo", num(partTicks))
	return -1
}

// FinishRun is the second of two transactions that save a long run. It
// takes nothing from the caller but their address: it replays the rest of
// the caller's waiting run from the state StartRun checked, refuses a
// forged score, records the run and clears the waiting state. It returns the
// rank on that day (1 is top) or 0 if it did not place.
//
// It panics, and so changes nothing, if the caller has no run waiting or
// the run's day has closed. Realm spec 4.12.
func FinishRun(cur realm) int {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("redknock: submit from a user account")
	}
	return finish(caller.Address().String(), Today(), runtime.ChainHeight())
}

// finish is FinishRun after the caller check, with the clock passed in.
func finish(player string, today int, height int64) int {
	w := waitingFor(player)
	if w == nil {
		panic("redknock: no run to finish")
	}
	if !board.Open(w.Day, today) {
		panic("redknock: day closed")
	}
	res, err := w.Check.Finish(w.Tape)
	refuse(err)
	rank := record(player, today, w.Day, w.Tape, w.Claimed, res, height)
	dropWaiting(player)
	return rank
}

// CancelRun clears the caller's waiting run. It reports whether there was one.
func CancelRun(cur realm) bool {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("redknock: submit from a user account")
	}
	return dropWaiting(caller.Address().String())
}

// PendingJSON is an address's waiting run, or {} when it has none:
// {"day":D,"claimed":C,"upTo":U,"ticks":T,"height":H,"tape":"..."}. The
// tape lets a client match the waiting run to the run it kept exactly.
func PendingJSON(addr string) string {
	w := waitingFor(addr)
	if w == nil {
		return "{}"
	}
	// A tape holds only the letters a to j and digits, so it needs no escaping.
	return `{"day":` + num(w.Day) +
		`,"claimed":` + num(w.Claimed) +
		`,"upTo":` + num(w.Check.At()) +
		`,"ticks":` + num(w.Check.Ticks()) +
		`,"height":` + board.Itoa(w.Height) +
		`,"tape":"` + w.Tape + `"}`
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
