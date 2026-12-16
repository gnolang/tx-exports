package redknock

import (
	"strings"
	"testing"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/board/v1"
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v1"
	"gno.land/p/nt/avl/v0"
)

// These tests call submit, the part of SubmitRun after the caller check,
// so they can choose the day. The crossing call itself is covered by the
// file tests. Testing 7.6.

const (
	testDay = 20800
	alice   = "g1alice"
	bob     = "g1bob"
)

func reset() {
	days = avl.Tree{}
	players = avl.Tree{}
	waiting = avl.Tree{}
	expiry = avl.Tree{}
}

// play runs a whole game on a day's mine and returns its tape and score.
// The idle player stands still; the autopilot plays like a bot.
func play(day int, autopilot bool) (string, int) {
	in := make([]int, 0, engine.RunTicks)
	g := engine.New(engine.DaySeed(day, engine.DaySalt))
	for !g.Done() {
		v := 0
		if autopilot {
			v = g.Autopilot(7)
		}
		g.Step(v)
		in = append(in, v)
	}
	return engine.EncodeTape(in), g.Score()
}

// panics runs f and returns the panic text, or "" if it did not panic.
func panics(f func()) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			if s, ok := r.(string); ok {
				msg = s
			} else {
				msg = "non-string panic"
			}
		}
	}()
	f()
	return ""
}

func TestGoodRunRecorded(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	if r := submit(alice, testDay, testDay, tape, score, 5); r != 1 {
		t.Fatalf("rank %d", r)
	}
	want := `[{"rank":1,"player":"g1alice","score":` + num(score) + `,"ticks":`
	if got := LeaderboardJSON(testDay); !strings.HasPrefix(got, want) {
		t.Errorf("leaderboard %s", got)
	}
	if got := PlayerJSON(alice); got != `{"best":`+num(score)+`,"bestDay":20800,"runs":1,"lastDay":20800}` {
		t.Errorf("player %s", got)
	}
	if RunInputs(testDay, 1) != tape || RunInputs(testDay, 2) != "" || RunInputs(testDay-1, 1) != "" {
		t.Errorf("RunInputs")
	}
}

func TestForgedScoreStoresNothing(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	msg := panics(func() { submit(alice, testDay, testDay, tape, score+1, 5) })
	want := "redknock: forged run: claimed " + num(score+1) + ", replay " + num(score)
	if msg != want {
		t.Errorf("got %q, want %q", msg, want)
	}
	if LeaderboardJSON(testDay) != "[]" || PlayerJSON(alice) != `{"best":0,"bestDay":0,"runs":0,"lastDay":0}` {
		t.Errorf("something was stored")
	}
}

func TestBadTapes(t *testing.T) {
	reset()
	in := make([]int, 0, engine.RunTicks+1)
	g := engine.New(engine.DaySeed(testDay, engine.DaySalt))
	for !g.Done() {
		g.Step(0)
		in = append(in, 0)
	}
	cases := []struct {
		tape string
		code int
	}{
		{"", 1},
		{"z", 2},
		{"a1", 3},
		{engine.EncodeTape(append(in, 0)), 4},
		{engine.EncodeTape(in[:len(in)-1]), 5},
	}
	for _, c := range cases {
		msg := panics(func() { submit(alice, testDay, testDay, c.tape, 0, 5) })
		if !strings.HasPrefix(msg, "redknock: ") || !strings.HasSuffix(msg, "(code "+num(c.code)+")") {
			t.Errorf("code %d: got %q", c.code, msg)
		}
	}
	if days.Size() != 0 || players.Size() != 0 {
		t.Errorf("a refused tape stored something")
	}
}

func TestDayWindow(t *testing.T) {
	reset()
	for _, day := range []int{testDay - 2, testDay + 1} {
		if msg := panics(func() { submit(alice, testDay, day, "a", 0, 5) }); msg != "redknock: day closed" {
			t.Errorf("day %d: %q", day, msg)
		}
	}
	tape, score := play(testDay-1, false)
	if r := submit(alice, testDay, testDay-1, tape, score, 5); r != 1 {
		t.Errorf("yesterday's run: rank %d", r)
	}
}

func TestResendChangesNothing(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	submit(alice, testDay, testDay, tape, score, 5)
	if r := submit(alice, testDay, testDay, tape, score, 9); r != 1 {
		t.Errorf("resend rank %d", r)
	}
	if !strings.Contains(PlayerJSON(alice), `"runs":1`) || dayBoard(testDay).N != 1 {
		t.Errorf("resend wrote: %s", PlayerJSON(alice))
	}
}

func TestOneEntryPerPlayerPerDay(t *testing.T) {
	reset()
	idle, idleScore := play(testDay, false)
	auto, autoScore := play(testDay, true)
	if idleScore == autoScore {
		t.Skip("the two runs score the same on this seed")
	}
	low, lowScore, high, highScore := idle, idleScore, auto, autoScore
	if lowScore > highScore {
		low, lowScore, high, highScore = auto, autoScore, idle, idleScore
	}
	submit(alice, testDay, testDay, low, lowScore, 5)
	if r := submit(alice, testDay, testDay, high, highScore, 6); r != 1 {
		t.Errorf("better run: rank %d", r)
	}
	if r := submit(alice, testDay, testDay, low, lowScore, 7); r != 0 {
		t.Errorf("worse run: rank %d", r)
	}
	d := dayBoard(testDay)
	if d.N != 1 || d.Runs[0].Score != highScore || d.Runs[0].Tape != high {
		t.Errorf("board %d entries, score %d", d.N, d.Runs[0].Score)
	}
	if !strings.Contains(PlayerJSON(alice), `"runs":3`) {
		t.Errorf("every replayed run counts: %s", PlayerJSON(alice))
	}
}

func TestTiesBreakByHeightThenAddress(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	submit(bob, testDay, testDay, tape, score, 8)
	if r := submit(alice, testDay, testDay, tape, score, 9); r != 2 {
		t.Errorf("later block should rank second, got %d", r)
	}
	if r := submit("g1carol", testDay, testDay, tape, score, 8); r != 2 {
		t.Errorf("same block, address after bob, got %d", r)
	}
	if r := submit("g1abe", testDay, testDay, tape, score, 8); r != 1 {
		t.Errorf("same block, address before bob, got %d", r)
	}
}

func TestEvictionIsBounded(t *testing.T) {
	reset()
	for day := testDay - 12; day <= testDay; day++ {
		days.Set(board.DayKey(day), &board.Day{Day: day})
	}
	// 13 boards, 7 kept: three calls remove 2, 2 and 2; the fourth none.
	for i, want := range []int{2, 2, 2, 0} {
		if n := evictOld(testDay); n != want {
			t.Errorf("call %d removed %d, want %d", i, n, want)
		}
	}
	if days.Size() != board.KeepDays || dayBoard(testDay-board.KeepDays+1) == nil || dayBoard(testDay-board.KeepDays) != nil {
		t.Errorf("kept %d boards", days.Size())
	}
}

func TestRenderPaths(t *testing.T) {
	reset()
	today := Today()
	tape, score := play(today, false)
	submit(alice, today, today, tape, score, 5)
	d := num(today)
	cases := []struct {
		path, want string
	}{
		{"", "**Day " + d + "**"},
		{"how", "How Redknock works"},
		{"day/" + d, "| " + num(score) + " |"},
		{"u/" + alice, "runs saved: 1"},
		{"u/g1nobody", "was not found"},
		{"run/" + d + "/1", "| Score | " + num(score) + " |"},
		{"run/" + d + "/2", "No run is stored"},
		{"nonsense", "was not found"},
	}
	for _, c := range cases {
		if got := Render(c.path); !strings.Contains(got, c.want) {
			t.Errorf("%q: missing %q in:\n%s", c.path, c.want, got)
		}
	}
	if strings.Contains(Render("u/g1nobody"), "g1nobody") {
		t.Errorf("an unknown address was echoed")
	}
}

func TestReads(t *testing.T) {
	if Version() != engine.RulesVersion {
		t.Errorf("Version")
	}
	if !strings.HasPrefix(DayInfoJSON(), `{"day":`+num(Today())+`,"seed":`) {
		t.Errorf("DayInfoJSON %s", DayInfoJSON())
	}
}

// Malformed calls: odd days, odd claims, odd tapes. Each is refused before
// anything is stored, and the realm still works afterwards. Testing 7.6.
func TestMalformedSubmitsStoreNothing(t *testing.T) {
	reset()
	tape, score := play(testDay, false)
	long := ""
	for len(long) <= engine.MaxTapeBytes {
		long += "ab"
	}
	cases := []struct {
		name    string
		day     int
		tape    string
		claimed int
		want    string
	}{
		{"negative day", -1, tape, score, "redknock: day closed"},
		{"far future day", 1 << 40, tape, score, "redknock: day closed"},
		{"far past day", testDay - 100000, tape, score, "redknock: day closed"},
		{"negative claim", testDay, tape, -score - 1, "redknock: forged run"},
		{"huge claim", testDay, tape, 1 << 40, "redknock: forged run"},
		{"tape too long", testDay, long, 0, "(code 1)"},
		{"upper case", testDay, "A", 0, "(code 2)"},
		{"unicode", testDay, "aé", 0, "(code 2)"},
		{"zero byte", testDay, "a\x00", 0, "(code 2)"},
		{"leading zero count", testDay, "a02", 0, "(code 3)"},
		{"count past the end", testDay, "a2401", 0, "(code 3)"},
		{"huge count", testDay, "a99999999999999999999", 0, "(code 3)"},
		{"tape for another day", testDay - 1, tape, score, ""},
	}
	for _, c := range cases {
		msg := panics(func() { submit(alice, testDay, c.day, c.tape, c.claimed, 5) })
		if c.want == "" {
			// Yesterday is open, but this tape was played on today's mine.
			// It is stored only if it really replays to its claim there.
			r, err := engine.Replay(engine.DaySeed(c.day, engine.DaySalt), c.tape)
			genuine := err == nil && r.Score == c.claimed
			if genuine == (msg != "") {
				t.Errorf("%s: genuine %v, panic %q", c.name, genuine, msg)
			}
			continue
		}
		if !strings.Contains(msg, c.want) {
			t.Errorf("%s: got %q, want %q", c.name, msg, c.want)
		}
	}
	if LeaderboardJSON(testDay) != "[]" {
		t.Errorf("a refused submit stored a run")
	}
	reset()
	if r := submit(alice, testDay, testDay, tape, score, 6); r != 1 {
		t.Errorf("the realm stopped working after refusals: rank %d", r)
	}
}

// A refusal after good runs leaves them exactly as they were.
func TestRefusalLeavesBoardIntact(t *testing.T) {
	reset()
	tape, score := play(testDay, true)
	submit(alice, testDay, testDay, tape, score, 5)
	before := LeaderboardJSON(testDay) + PlayerJSON(alice) + PlayerJSON(bob)
	panics(func() { submit(bob, testDay, testDay, tape, score+500, 6) })
	panics(func() { submit(alice, testDay, testDay, tape+"b", score, 6) })
	panics(func() { submit(alice, testDay, testDay+1, tape, score, 6) })
	if after := LeaderboardJSON(testDay) + PlayerJSON(alice) + PlayerJSON(bob); after != before {
		t.Errorf("refusals changed storage:\n%s\n%s", before, after)
	}
}

// Many players on one day: the board keeps the best TopN in order, each
// player once, and every list read stays well formed.
func TestBoardFillsAndOrders(t *testing.T) {
	reset()
	tapes := make([]string, 0, 3)
	scores := make([]int, 0, 3)
	for _, r := range []uint32{3, 7, 11} {
		in := make([]int, 0, engine.RunTicks)
		g := engine.New(engine.DaySeed(testDay, engine.DaySalt))
		for !g.Done() {
			v := g.Autopilot(r)
			g.Step(v)
			in = append(in, v)
		}
		tapes = append(tapes, engine.EncodeTape(in))
		scores = append(scores, g.Score())
	}
	idle, idleScore := play(testDay, false)
	tapes = append(tapes, idle)
	scores = append(scores, idleScore)
	for p := 0; p < board.TopN+5; p++ {
		k := p % len(tapes)
		submit("g1player"+num(100+p), testDay, testDay, tapes[k], scores[k], int64(10+p))
	}
	d := dayBoard(testDay)
	if d == nil || d.N != board.TopN {
		t.Fatalf("board holds the wrong number of runs")
	}
	for i := 1; i < d.N; i++ {
		if board.Before(&d.Runs[i], &d.Runs[i-1]) {
			t.Errorf("rank %d is above rank %d", i+1, i)
		}
		for j := 0; j < i; j++ {
			if d.Runs[i].Player == d.Runs[j].Player {
				t.Errorf("player %s twice", d.Runs[i].Player)
			}
		}
	}
	js := LeaderboardJSON(testDay)
	if !strings.HasPrefix(js, `[{"rank":1,`) || !strings.HasSuffix(js, "}]") || strings.Count(js, `"rank":`) != board.TopN {
		t.Errorf("leaderboard JSON %s", js)
	}
	for r := 1; r <= board.TopN; r++ {
		if RunInputs(testDay, r) == "" {
			t.Errorf("rank %d has no tape", r)
		}
	}
	for _, r := range []int{0, -1, board.TopN + 1, 1 << 30} {
		if RunInputs(testDay, r) != "" {
			t.Errorf("rank %d returned a tape", r)
		}
	}
}

// Render never echoes what a visitor typed, whatever the path.
func TestRenderOddPaths(t *testing.T) {
	reset()
	for _, p := range []string{
		"<script>alert(1)</script>", "u/<b>", "day/-1", "day/9999999", "run/1/0", "run/1/11",
		"run/x/y", "u/g1" + strings.Repeat("a", 300), "how/extra", "day/20800/", "//", "?", "u/?x",
		"](javascript:alert(1))", "day/20800?x=<i>", strings.Repeat("/", 50),
	} {
		got := Render(p)
		if got == "" {
			t.Errorf("%q: empty page", p)
		}
		for _, bad := range []string{"<script", "<b>", "javascript:", "<i>"} {
			if strings.Contains(got, bad) {
				t.Errorf("%q: page echoes %q", p, bad)
			}
		}
	}
}

// short plays a day's mine sending one symbol every tick (place, and move
// or stand) until the run ends, about 280 ticks of the player knocking
// itself out. It is a genuine run that costs a seventh of a full one to
// replay, so the tests below stay cheap in Gno.
func short(day, sym int) (string, int) {
	in := make([]int, 0, engine.RunTicks)
	g := engine.New(engine.DaySeed(day, engine.DaySalt))
	for !g.Done() {
		g.Step(sym)
		in = append(in, sym)
	}
	return engine.EncodeTape(in), g.Score()
}

// The stored entry is the replay's, not the client's: score, ticks, hash,
// rules version and block height. Testing 7.6, good run recorded.
func TestStoredEntryIsTheReplay(t *testing.T) {
	reset()
	tape, score := short(testDay, 8)
	res, err := engine.Replay(engine.DaySeed(testDay, engine.DaySalt), tape)
	if err != nil || res.Score != score {
		t.Fatalf("replay %v %v", res, err)
	}
	if r := submit(alice, testDay, testDay, tape, score, 42); r != 1 {
		t.Fatalf("rank %d", r)
	}
	e, ok := entryAt(testDay, 1)
	if !ok || e.Player != alice || e.Score != res.Score || e.Ticks != res.Ticks || e.Hash != res.Hash ||
		e.Rules != engine.RulesVersion || e.Height != 42 || e.Tape != tape {
		t.Errorf("stored %+v, replay %+v", e, res)
	}
	want := `"score":` + num(res.Score) + `,"ticks":` + num(res.Ticks) + `,"hash":`
	if !strings.Contains(LeaderboardJSON(testDay), want) {
		t.Errorf("leaderboard %s", LeaderboardJSON(testDay))
	}
}

// A genuine run that does not make a full top list returns rank 0, leaves
// the list as it was, and still counts in the player's record. Realm spec
// 4.2: "or 0 if it did not place".
func TestRunOffTheFullBoardRanksZero(t *testing.T) {
	reset()
	for p := 0; p < board.TopN; p++ {
		placeRun(testDay, board.Entry{Player: "g1top" + num(p), Score: 5000 + p, Ticks: 2400, Height: 1, Tape: "a2400"})
	}
	before := LeaderboardJSON(testDay)
	tape, score := short(testDay, 5)
	if r := submit(alice, testDay, testDay, tape, score, 9); r != 0 {
		t.Fatalf("a run below a full board ranked %d", r)
	}
	if LeaderboardJSON(testDay) != before {
		t.Errorf("the board changed")
	}
	if got := PlayerJSON(alice); got != `{"best":`+num(score)+`,"bestDay":20800,"runs":1,"lastDay":20800}` {
		t.Errorf("player %s", got)
	}
}

// Eviction is a write, so it happens only after a run is checked: refused
// runs leave old boards alone, and a good run removes at most MaxEvict.
// Realm spec 4.3, eviction.
func TestEvictionOnlyAfterChecks(t *testing.T) {
	reset()
	for day := testDay - 12; day < testDay; day++ {
		days.Set(board.DayKey(day), &board.Day{Day: day})
	}
	tape, score := short(testDay, 8)
	panics(func() { submit(alice, testDay, testDay, tape, score+1, 5) })
	panics(func() { submit(alice, testDay, testDay-2, tape, score, 5) })
	panics(func() { submit(alice, testDay, testDay, "z", 0, 5) })
	if days.Size() != 12 {
		t.Fatalf("a refused run evicted: %d boards left of 12", days.Size())
	}
	if r := submit(alice, testDay, testDay, tape, score, 5); r != 1 {
		t.Fatalf("rank %d", r)
	}
	// 12 old boards, two removed, today's added.
	if days.Size() != 12-board.MaxEvict+1 || dayBoard(testDay-12) != nil || dayBoard(testDay-11) != nil || dayBoard(testDay-10) == nil {
		t.Errorf("after one good run: %d boards", days.Size())
	}
}

// A player's page lists their kept days, newest first, with rank and
// score, each linked. Realm spec 4.6, u/<address>.
func TestPlayerPageListsRecentDays(t *testing.T) {
	reset()
	today := Today()
	t1, s1 := short(today-1, 8)
	t0, s0 := short(today, 5)
	submit(alice, today, today-1, t1, s1, 5)
	submit(bob, today, today, t0, s0, 6)
	submit(alice, today, today, t0, s0, 7)
	rec := recentDays(alice)
	if len(rec) != 2 || rec[0].Day != today || rec[0].Rank != 2 || rec[0].Score != s0 ||
		rec[1].Day != today-1 || rec[1].Rank != 1 || rec[1].Score != s1 {
		t.Fatalf("recent days %+v", rec)
	}
	page := Render("u/" + alice)
	for _, want := range []string{
		"runs saved: 2",
		"| [" + num(today) + "](" + linkBase + ":day/" + num(today) + ") | [2](" + linkBase + ":run/" + num(today) + "/2) | " + num(s0) + " |",
		"| [" + num(today-1) + "](" + linkBase + ":day/" + num(today-1) + ") | [1](",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("player page missing %q:\n%s", want, page)
		}
	}
	table := page[strings.Index(page, "| Day |"):]
	if strings.Index(table, "day/"+num(today)+")") > strings.Index(table, "day/"+num(today-1)+")") {
		t.Errorf("newest day should come first:\n%s", page)
	}
}

// Reads of a day with no runs, a closed day and a future day are well
// formed and say so; no read panics. Realm spec 4.2 and 4.6.
func TestEmptyAndFarDays(t *testing.T) {
	reset()
	today := Today()
	if LeaderboardJSON(today) != "[]" || RunInputs(today, 1) != "" || PlayerJSON("g1nobody") != `{"best":0,"bestDay":0,"runs":0,"lastDay":0}` {
		t.Errorf("empty reads")
	}
	cases := []struct {
		path, want string
	}{
		{"day/" + num(today), "No runs yet"},
		{"day/" + num(today+1), "has not started"},
		{"day/" + num(today-board.KeepDays), "this one has gone"},
		{"run/" + num(today) + "/1", "No run is stored"},
		{"", "No runs yet"},
	}
	for _, c := range cases {
		if got := Render(c.path); !strings.Contains(got, c.want) {
			t.Errorf("%q: missing %q in:\n%s", c.path, c.want, got)
		}
	}
}
