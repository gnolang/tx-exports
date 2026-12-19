package headcount

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The tests drive meter.record directly with chosen days, because the
// day is the one input a test cannot set through Hit. Hit itself, with
// real call chains, is covered by the z_*_filetest.gno files.

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")

	testMeters int
)

// newMeter opens a meter under a path no other test uses.
func newMeter() *meter {
	testMeters++
	return openMeter("gno.land/r/test/m"+strconv.Itoa(testMeters), 100)
}

func mustPanic(t *testing.T, what string, fn func()) {
	defer func() {
		if recover() == nil {
			t.Fatalf("%s must panic", what)
		}
	}()
	fn()
}

func TestRecordFirstCall(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")

	uassert.Equal(t, int64(1), m.calls)
	uassert.Equal(t, int64(1), m.users)
	uassert.Equal(t, int64(0), m.returning)
	d := m.day(100)
	uassert.Equal(t, int64(1), d.calls)
	uassert.Equal(t, int64(1), d.active)
	uassert.Equal(t, int64(1), d.fresh)
	uassert.Equal(t, int64(1), d.resting)
}

func TestSameUserSameDayIsOneUser(t *testing.T) {
	m := newMeter()
	for i := 0; i < 5; i++ {
		m.record(alice, 100, "")
	}
	uassert.Equal(t, int64(5), m.calls)
	uassert.Equal(t, int64(1), m.users)
	d := m.day(100)
	uassert.Equal(t, int64(5), d.calls)
	uassert.Equal(t, int64(1), d.active, "five calls, one active user")
	uassert.Equal(t, int64(0), m.returning, "same day is not a return")
}

func TestReturningCountsOncePerUser(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")
	m.record(alice, 101, "")
	m.record(alice, 102, "")
	m.record(bob, 102, "")

	uassert.Equal(t, int64(1), m.returning, "alice returned, bob did not")
	uassert.Equal(t, int64(2), m.day(102).active)
	uassert.Equal(t, int64(1), m.day(102).fresh)
	v, ok := m.visitor(alice)
	uassert.True(t, ok)
	uassert.Equal(t, int64(100), v.first)
	uassert.Equal(t, int64(102), v.last)
	uassert.Equal(t, int64(3), v.days)
	uassert.Equal(t, int64(3), v.calls)
}

func TestRestingMovesWithTheUser(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")
	m.record(bob, 100, "")
	uassert.Equal(t, int64(2), m.day(100).resting)

	m.record(alice, 105, "")
	uassert.Equal(t, int64(1), m.day(100).resting, "alice left day 100")
	uassert.Equal(t, int64(1), m.day(105).resting, "and rests on day 105")
}

func TestActiveWindowIsExact(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "") // only day 100
	m.record(bob, 100, "")
	m.record(bob, 110, "") // back on day 110
	m.record(carol, 120, "")

	uassert.Equal(t, int64(3), m.activeBetween(100, 120))
	uassert.Equal(t, int64(2), m.activeBetween(101, 120), "alice was last seen before the window")
	uassert.Equal(t, int64(1), m.activeBetween(111, 120))
	uassert.Equal(t, int64(1), m.activeBetween(120, 120))
	uassert.Equal(t, int64(0), m.activeBetween(121, 130))
	uassert.Equal(t, int64(3), m.activeBetween(0, 999), "window wider than history")
	uassert.Equal(t, int64(0), m.activeBetween(120, 100), "empty window")
}

// The read side trusts three sums. Check them after a mixed history.
func TestInvariants(t *testing.T) {
	m := newMeter()
	people := []address{alice, bob, carol}
	// A fixed, uneven pattern: user i calls on day d when (d*7+i*3)%4 != 0.
	for d := int64(100); d < 140; d++ {
		for i, p := range people {
			if (int(d)*7+i*3)%4 != 0 {
				m.record(p, d, "")
				if i == 0 {
					m.record(p, d, "") // alice calls twice
				}
			}
		}
	}

	var calls, fresh, resting int64
	for day := m.firstDay; day <= m.curDay; day++ {
		d := m.day(day)
		calls += d.calls
		fresh += d.fresh
		resting += d.resting
		if d.active > int64(len(people)) {
			t.Fatalf("impossible day record: %d active", d.active)
		}
	}
	uassert.Equal(t, m.calls, calls, "sum of daily calls")
	uassert.Equal(t, m.users, fresh, "every user is fresh exactly once")
	uassert.Equal(t, m.users, resting, "every user rests on exactly one day")
	uassert.Equal(t, m.users, m.returning, "all three came back")
}

// Days with no calls still get a record, so a day is found by position.
func TestQuietDaysKeepTheirPlace(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")
	m.record(bob, 107, "")

	uassert.Equal(t, 7*dayLen, len(m.past.days), "days 100 to 106 are closed")
	uassert.Equal(t, int64(1), m.day(100).calls)
	uassert.Equal(t, int64(0), m.day(103).calls)
	uassert.Equal(t, int64(1), m.day(107).calls)
	uassert.Equal(t, int64(0), m.day(99).calls, "before the first day")
	uassert.Equal(t, int64(0), m.day(108).calls, "after today")
}

// Block time never goes back. If it somehow did, the call is counted on
// the current day and history stays as it was.
func TestAnEarlierDayIsCountedToday(t *testing.T) {
	m := newMeter()
	m.record(alice, 105, "")
	before := m.past.days
	m.record(bob, 101, "")

	uassert.Equal(t, before, m.past.days)
	uassert.Equal(t, int64(2), m.day(105).active)
	v, _ := m.visitor(bob)
	uassert.Equal(t, int64(105), v.first)
}

// Many users, so that shards hold several records and the binary
// search and the sorted insert are really used.
func TestManyUsersAreAllFound(t *testing.T) {
	m := newMeter()
	const n = 600
	for i := 0; i < n; i++ {
		m.record(testutils.TestAddress("many"+strconv.Itoa(i)), 100, "")
	}
	for i := 0; i < n; i += 3 {
		m.record(testutils.TestAddress("many"+strconv.Itoa(i)), 101, "")
	}
	uassert.Equal(t, int64(n), m.users)
	uassert.Equal(t, int64(n/3), m.returning)

	for i := 0; i < n; i++ {
		v, ok := m.visitor(testutils.TestAddress("many" + strconv.Itoa(i)))
		if !ok {
			t.Fatalf("user %d lost", i)
		}
		want := int64(1)
		if i%3 == 0 {
			want = 2
		}
		if v.calls != want || v.days != want {
			t.Fatalf("user %d: %d calls on %d days, want %d", i, v.calls, v.days, want)
		}
	}
	_, ok := m.visitor(testutils.TestAddress("stranger"))
	uassert.False(t, ok)

	// The walk visits everyone once, and every shard is sorted.
	seen := 0
	m.eachVisitor(func(addr string, _ visitor) bool {
		seen++
		return false
	})
	uassert.Equal(t, n, seen)
	for _, sh := range m.shards {
		if sh == nil {
			continue
		}
		for i := 1; i < len(sh.recs)/recLen; i++ {
			if sh.recs[(i-1)*recLen:(i-1)*recLen+addrLen] >= sh.recs[i*recLen:i*recLen+addrLen] {
				t.Fatalf("shard not sorted at %d", i)
			}
		}
	}
}

func TestLabels(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "play")
	m.record(alice, 100, "play")
	m.record(bob, 100, "claim")
	m.record(bob, 100, "")

	play, _ := m.labelCalls("play")
	claim, _ := m.labelCalls("claim")
	never, at := m.labelCalls("never")
	uassert.Equal(t, int64(2), play)
	uassert.Equal(t, int64(1), claim)
	uassert.Equal(t, int64(0), never)
	uassert.Equal(t, -1, at)
	uassert.Equal(t, "play=2\nclaim=1\n", m.labels)
	uassert.Equal(t, int64(4), m.calls, "labelled calls are calls too")
}

// One label must not match inside another ("play" in "replay").
func TestLabelsThatContainEachOther(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "replay")
	m.record(alice, 100, "play")
	m.record(alice, 100, "play")
	m.record(alice, 100, "pla")

	replay, _ := m.labelCalls("replay")
	play, _ := m.labelCalls("play")
	pla, _ := m.labelCalls("pla")
	uassert.Equal(t, int64(1), replay)
	uassert.Equal(t, int64(2), play)
	uassert.Equal(t, int64(1), pla)
}

// A 13th label must not fail the caller's transaction: the call is
// counted and only the label is dropped.
func TestLabelLimit(t *testing.T) {
	m := newMeter()
	names := []string{"a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9", "b1", "b2", "b3"}
	for _, n := range names {
		uassert.False(t, m.record(alice, 100, n))
	}
	uassert.False(t, m.record(alice, 100, "a1"), "an existing label still works at the limit")

	uassert.True(t, m.record(alice, 100, "one-too-many"), "the 13th label is reported as dropped")
	uassert.Equal(t, 12, m.labelCount())
	dropped, at := m.labelCalls("one-too-many")
	uassert.Equal(t, int64(0), dropped)
	uassert.Equal(t, -1, at)
	uassert.Equal(t, int64(14), m.calls, "the call itself is counted")
	uassert.Equal(t, int64(14), m.day(100).calls)
}

// A full meter stops counting instead of failing its host.
func TestFullMeterStopsQuietly(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")
	m.calls = maxCalls
	m.record(bob, 100, "x")
	uassert.Equal(t, int64(maxCalls), m.calls)
	uassert.Equal(t, int64(1), m.users)
	uassert.Equal(t, "", m.labels)
}

func TestIsRealmPath(t *testing.T) {
	uassert.True(t, isRealmPath("gno.land/r/alice/dice"))
	uassert.True(t, isRealmPath("example.org/r/x"))
	uassert.False(t, isRealmPath("gno.land/p/alice/lib"))
	uassert.False(t, isRealmPath("gno.land/e/g1abc/run"))
	uassert.False(t, isRealmPath(""))
	uassert.False(t, isRealmPath("/r/x"))
}

func TestPlainPage(t *testing.T) {
	m := newMeter()
	m.record(alice, today(), "")
	page := Render(strings.TrimPrefix(m.path, "gno.land/"))
	uassert.True(t, strings.Contains(page, "| People | 1 |"), page)
	uassert.True(t, strings.Contains(page, "| Here today | 1 |"), page)

	missing := Render("r/alice/<script>")
	uassert.True(t, strings.HasPrefix(missing, "# Not counted"))
	uassert.False(t, strings.Contains(missing, "<script>"), "a typed path is never echoed")
	uassert.True(t, strings.Contains(Render(""), "headcount.Hit(cross(cur))"))
}

func TestValidLabel(t *testing.T) {
	good := []string{"a", "play", "claim-reward", "step_2", "abcdefghijklmnopqrstuvwx"}
	bad := []string{"", "Play", "two words", "a/b", "<b>", "é", "abcdefghijklmnopqrstuvwxy", "a|b", "a\nb", "a=b"}
	for _, s := range good {
		uassert.True(t, validLabel(s), s)
	}
	for _, s := range bad {
		uassert.False(t, validLabel(s), s)
	}
}

func TestEncDec(t *testing.T) {
	for _, n := range []int64{0, 1, 31, 32, 20789, maxDay} {
		uassert.Equal(t, n, dec(enc(n, 4)))
		uassert.Equal(t, 4, len(enc(n, 4)))
	}
	uassert.Equal(t, int64(maxCalls), dec(enc(maxCalls, 7)))
	uassert.True(t, enc(20789, 4) < enc(20790, 4), "encoded numbers must sort like the numbers")
	uassert.True(t, enc(31, 4) < enc(32, 4))
}

func TestEncRefusesWhatDoesNotFit(t *testing.T) {
	mustPanic(t, "enc(-1)", func() { enc(-1, 4) })
	mustPanic(t, "enc(maxDay+1)", func() { enc(maxDay+1, 4) })
}

func TestDecRejectsDamage(t *testing.T) {
	for _, bad := range []string{"00w0", "00 0", "00A0"} {
		mustPanic(t, "dec("+bad+")", func() { dec(bad) })
	}
}

// Two realms must never see each other's records.
func TestMetersDoNotMix(t *testing.T) {
	a, b := newMeter(), newMeter()
	a.record(alice, 100, "x")
	a.record(bob, 101, "")
	b.record(alice, 100, "")

	uassert.Equal(t, int64(2), a.users)
	uassert.Equal(t, int64(1), b.users)
	uassert.Equal(t, int64(2), a.activeBetween(0, 999))
	uassert.Equal(t, int64(1), b.activeBetween(0, 999))
	x, _ := b.labelCalls("x")
	uassert.Equal(t, int64(0), x)
	_, bobInB := b.visitor(bob)
	uassert.False(t, bobInB)
	uassert.True(t, getMeter(a.path) == a && getMeter(b.path) == b, "the directory finds each meter")
	uassert.True(t, getMeter("gno.land/r/test/nobody") == nil)
}

// Readers can pass any text as an address. A malformed one is not
// found; it must never panic in the caller.
func TestMalformedAddressIsNotFound(t *testing.T) {
	m := newMeter()
	m.record(alice, 100, "")
	for _, bad := range []address{"", "g1", "nope", address("g1" + strings.Repeat("b", 38)), address("x1" + alice.String()[2:])} {
		uassert.False(t, Seen(m.path, bad), string(bad))
		_, _, _, _, ok := Visitor(m.path, bad)
		uassert.False(t, ok, string(bad))
	}
	uassert.True(t, Seen(m.path, alice))
}

// Test addresses from testutils share their first characters, so they
// all land in one shard. Package addresses are hashes, like real user
// addresses, and spread over every shard.
func TestUsersSpreadOverShards(t *testing.T) {
	m := newMeter()
	const n = 400
	addrs := make([]address, n)
	for i := 0; i < n; i++ {
		addrs[i] = chain.PackageAddress("gno.land/r/spread/u" + strconv.Itoa(i))
		m.record(addrs[i], 100+int64(i/150), "") // days only move forward
	}
	used := 0
	total := 0
	for _, sh := range m.shards {
		if sh != nil {
			used++
			total += len(sh.recs) / recLen
		}
	}
	uassert.Equal(t, userShards, used, "400 hashed addresses fill all 32 shards")
	uassert.Equal(t, n, total)
	uassert.Equal(t, int64(n), m.users)
	for i, a := range addrs {
		v, ok := m.visitor(a)
		if !ok || v.first != 100+int64(i/150) {
			t.Fatalf("user %d not found or wrong: %v", i, ok)
		}
	}
	seen := 0
	m.eachVisitor(func(_ string, _ visitor) bool { seen++; return false })
	uassert.Equal(t, n, seen)
	people := People(m.path, 390, 50)
	uassert.Equal(t, 10, len(people), "the last page holds the rest")
}
