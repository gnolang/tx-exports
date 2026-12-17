package redknock

import (
	"strings"
	"testing"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v0"
)

// Two-part saves: StartRun checks the first PartTicks ticks and keeps the
// state, FinishRun checks the rest. Realm spec 4.12, testing 7.6.

// knockerTape is the knocker golden on day 20801: 297 ticks, score 30.
const knockerTape = "a3b9a5fa8e6afa16b4gb7dad4b14da5fafc6ha3d2c9hc13a5b2gb12db18chc5d11b5gbfa4e7d2id3a5e12de5jc5d2b2ed6cac5a2b2a3e2b4gbd3id15a2b6"

func TestTwoPartRecordsWhatSubmitRecords(t *testing.T) {
	reset()
	tape, score := play(testDay, true)
	if r := submit(bob, testDay, testDay, tape, score, 5); r != 1 {
		t.Fatalf("submit rank %d", r)
	}
	oneTx, _ := entryAt(testDay, 1)

	reset()
	if r := start(bob, testDay, testDay, tape, score, 4); r != -1 {
		t.Fatalf("start returned %d", r)
	}
	if got := PlayerJSON(bob); !strings.Contains(got, `"runs":0`) {
		t.Errorf("part one counted a run: %s", got)
	}
	if LeaderboardJSON(testDay) != "[]" {
		t.Errorf("part one placed a run: %s", LeaderboardJSON(testDay))
	}
	want := `{"day":20800,"claimed":` + num(score) + `,"upTo":1200,"ticks":2400,"height":4,"tape":"` + tape + `"}`
	if got := PendingJSON(bob); got != want {
		t.Errorf("pending %s", got)
	}
	if r := finish(bob, testDay, 5); r != 1 {
		t.Fatalf("finish rank %d", r)
	}
	twoTx, _ := entryAt(testDay, 1)
	if twoTx != oneTx {
		t.Errorf("two parts stored %+v, one submit %+v", twoTx, oneTx)
	}
	if PendingJSON(bob) != "{}" || waitingCount() != 0 || expiry.Size() != 0 {
		t.Errorf("waiting state left after finish")
	}
	if got := PlayerJSON(bob); !strings.Contains(got, `"runs":1`) {
		t.Errorf("player %s", got)
	}
}

func TestFinishNeedsAFirstPart(t *testing.T) {
	reset()
	if msg := panics(func() { finish(alice, testDay, 5) }); msg != "redknock: no run to finish" {
		t.Errorf("finish with nothing waiting: %q", msg)
	}
	// Another player's waiting run is not the caller's.
	tape, score := play(testDay, false)
	if r := start(bob, testDay, testDay, tape, score, 4); r != -1 {
		t.Fatalf("start %d", r)
	}
	if msg := panics(func() { finish(alice, testDay, 5) }); msg != "redknock: no run to finish" {
		t.Errorf("finish of someone else's run: %q", msg)
	}
	if PendingJSON(alice) != "{}" || PendingJSON(bob) == "{}" {
		t.Errorf("pending moved between players")
	}
}

func TestForgedScoreIsRefusedAtTheFinish(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	if r := start(alice, testDay, testDay, tape, score+1, 4); r != -1 {
		t.Fatalf("start %d", r)
	}
	msg := panics(func() { finish(alice, testDay, 5) })
	if msg != "redknock: forged run: claimed "+num(score+1)+", replay "+num(score) {
		t.Errorf("forged finish: %q", msg)
	}
	if LeaderboardJSON(testDay) != "[]" || playerRecord(alice) != nil {
		t.Errorf("a forged run was recorded")
	}
	// The refusal comes before the waiting run is cleared.
	if PendingJSON(alice) == "{}" {
		t.Errorf("refusal wrote")
	}
}

func TestStartRefusesWhatSubmitRefuses(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	var in [engine.RunTicks]int
	n, _ := engine.DecodeTape(tape, in[:])
	short := engine.EncodeTape(in[:n-1])
	cases := []struct {
		day, today int
		tape, want string
	}{
		{testDay, testDay + 2, tape, "redknock: day closed"},
		{testDay + 1, testDay, tape, "redknock: day closed"},
		{testDay, testDay, "", "(code 1)"},
		{testDay, testDay, "z", "(code 2)"},
		{testDay, testDay, "aa", "(code 3)"},
		{testDay, testDay, short, ""}, // one input short: refused at the finish
	}
	for _, c := range cases {
		msg := panics(func() { start(alice, c.today, c.day, c.tape, score, 4) })
		if c.want == "" {
			if msg != "" {
				t.Errorf("start of a short tape refused early: %q", msg)
			}
			continue
		}
		if !strings.Contains(msg, c.want) {
			t.Errorf("start day %d today %d: %q, want %q", c.day, c.today, msg, c.want)
		}
	}
	if msg := panics(func() { finish(alice, testDay, 5) }); !strings.Contains(msg, "(code 5)") {
		t.Errorf("finish of a short tape: %q", msg)
	}
}

func TestShortRunSavesInOnePart(t *testing.T) {
	reset()
	day := 20801
	if r := start(alice, day, day, knockerTape, 30, 4); r != 1 {
		t.Fatalf("short run: rank %d", r)
	}
	if PendingJSON(alice) != "{}" {
		t.Errorf("short run left a waiting run")
	}
	if msg := panics(func() { start(bob, day, day, knockerTape, 31, 4) }); !strings.HasPrefix(msg, "redknock: forged run") {
		t.Errorf("short forged run: %q", msg)
	}
}

func TestNewStartReplacesTheOldOne(t *testing.T) {
	reset()
	idle, idleScore := play(testDay, false)
	auto, autoScore := play(testDay, true)
	start(alice, testDay, testDay, idle, idleScore, 4)
	start(alice, testDay, testDay, auto, autoScore, 6)
	if waitingCount() != 1 || expiry.Size() != 1 {
		t.Fatalf("%d waiting, %d in expiry", waitingCount(), expiry.Size())
	}
	if !strings.Contains(PendingJSON(alice), `"height":6`) {
		t.Errorf("pending %s", PendingJSON(alice))
	}
	finish(alice, testDay, 7)
	if RunInputs(testDay, 1) != auto {
		t.Errorf("finish recorded the replaced run")
	}
	// Starting a run that is already recorded waits for nothing.
	if r := start(alice, testDay, testDay, auto, autoScore, 8); r != 1 || PendingJSON(alice) != "{}" {
		t.Errorf("restart of a recorded run: %d %s", r, PendingJSON(alice))
	}
}

func TestCancelRun(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	start(alice, testDay, testDay, tape, score, 4)
	if !dropWaiting(alice) || dropWaiting(alice) {
		t.Errorf("cancel twice")
	}
	if waitingCount() != 0 || expiry.Size() != 0 {
		t.Errorf("cancel left state")
	}
	if msg := panics(func() { finish(alice, testDay, 5) }); msg != "redknock: no run to finish" {
		t.Errorf("finish after cancel: %q", msg)
	}
}

// waitFake stores a waiting run without replaying, for the storage tests.
func waitFake(addr string, day int) {
	c, err := engine.StartCheck(engine.DaySeed(day, engine.DaySalt), knockerTape)
	if err != nil {
		panic(err.Error())
	}
	keepWaiting(addr, &waitingRun{Day: day, Tape: knockerTape, Claimed: 30, Height: 1, Check: c})
}

func TestWaitingRunsExpireWithTheirDay(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	start(alice, testDay, testDay, tape, score, 4)
	// Two days on the day has closed: the finish is refused.
	if msg := panics(func() { finish(alice, testDay+2, 5) }); msg != "redknock: day closed" {
		t.Errorf("finish after the day closed: %q", msg)
	}
	for i := 0; i < 5; i++ {
		waitFake("g1old"+num(i), testDay-1)
	}
	waitFake(bob, testDay+2)
	// Each sweep removes at most MaxEvict expired runs, oldest day first,
	// and never one whose day is still open.
	if n := expireWaiting(testDay + 2); n != 2 || waitingCount() != 5 {
		t.Fatalf("first sweep removed %d, %d left", n, waitingCount())
	}
	for expireWaiting(testDay+2) > 0 {
	}
	if waitingCount() != 1 || PendingJSON(bob) == "{}" || PendingJSON(alice) != "{}" {
		t.Errorf("after sweeps: %d waiting", waitingCount())
	}
	if expiry.Size() != waiting.Size() {
		t.Errorf("trees out of step: %d vs %d", expiry.Size(), waiting.Size())
	}
}

func TestWaitingListIsBounded(t *testing.T) {
	reset()
	for i := 0; i < MaxWaiting; i++ {
		waitFake("g1p"+num(i), testDay)
	}
	tape, score := play(testDay, false)
	if msg := panics(func() { start(alice, testDay, testDay, tape, score, 4) }); msg != "redknock: too many runs waiting, try again soon" {
		t.Errorf("start on a full list: %q", msg)
	}
	// A player who already waits may replace their own run.
	if r := start("g1p7", testDay, testDay, tape, score, 4); r != -1 {
		t.Errorf("replace on a full list: %d", r)
	}
	// Expired runs make room.
	reset()
	for i := 0; i < MaxWaiting; i++ {
		waitFake("g1p"+num(i), testDay-2)
	}
	if r := start(alice, testDay, testDay, tape, score, 4); r != -1 {
		t.Errorf("start after expiry made room: %d", r)
	}
}

func TestPartTicks(t *testing.T) {
	if PartTicks() != engine.RunTicks/2 || PartTicks() != 1200 {
		t.Errorf("PartTicks %d", PartTicks())
	}
}
