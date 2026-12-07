package seatbond

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

const pkg = "gno.land/r/g18fgpe74qtv9m8edu5f50x4l89vl72ym2sgrn3z/seatbond"

func setup() address {
	events = nil
	reputations = make(map[string]Reputation)
	host := testAddress("host")
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(100, 0)
	testing.IssueCoins(chain.PackageAddress(pkg), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	return host
}
func balance(w address) int64 { return banker.NewReadonlyBanker().GetCoin(w, "ugnot") }

const code = "sixteen-random-words-test"

func TestRevealSplitAndDust(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 3, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	a := testAddress("a")
	b := testAddress("b")
	c := testAddress("c")
	w := testAddress("wait")
	for _, who := range []address{a, b, c, w} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	ba := balance(a)
	bb := balance(b)
	bw := balance(w)
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(300, 0)
	CheckIn(cross(cur), 1, HashCheckIn(1, "incorrect-long-code", string(a)))
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	equal(t, ba, balance(a))
	equal(t, 0, reputations[string(a)].Attended)
	testing.SetRealm(testing.NewUserRealm(b))
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(b)))
	truth(t, strings.Contains(Render("event/1"), "Check-ins submitted: 2"))
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(400, 0)
	Reveal(cross(cur), 1, code)
	equal(t, ba+7, balance(a))
	equal(t, bb+8, balance(b))
	equal(t, bw+5, balance(w))
	equal(t, 1, reputations[string(c)].Missed)
	equal(t, 66, reputations[string(host)].RateSum)
	equal(t, "event is closed", revive(func() { Reveal(cross(cur), 1, code) }))
	equal(t, "event is closed", revive(func() { Refund(cross(cur), 1) }))
	for _, v := range [][2]string{{"", "SeatBond"}, {"event/1", "settled"}, {"event/1", "Reveal deadline"}, {"person/" + string(a), "Attendance rate:** 100%"}} {
		truth(t, strings.Contains(Render(v[0]), v[1]))
	}
}
func TestCopiedAndWrongCommits(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 3, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	a := testAddress("a")
	b := testAddress("b")
	c := testAddress("c")
	for _, who := range []address{a, b, c} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(300, 0)
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	testing.SetRealm(testing.NewUserRealm(b))
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	testing.SetRealm(testing.NewUserRealm(c))
	CheckIn(cross(cur), 1, HashCheckIn(1, "wrong-code-long-enough", string(c)))
	ba := balance(a)
	bb := balance(b)
	bc := balance(c)
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(400, 0)
	Reveal(cross(cur), 1, code)
	equal(t, ba+15, balance(a))
	equal(t, bb, balance(b))
	equal(t, bc, balance(c))
	equal(t, "missed", events[0].Entries[1].State)
	equal(t, "missed", events[0].Entries[2].State)
}
func TestWindowsAndRevealAuthority(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 3, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	a := testAddress("a")
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(110, 4)
	equal(t, "send exactly the published deposit", revive(func() { Join(cross(cur), 1) }))
	stamp(110, 5)
	Join(cross(cur), 1)
	stamp(299, 0)
	equal(t, "outside check-in window", revive(func() { CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a))) }))
	stamp(300, 0)
	equal(t, "invalid check-in commitment", revive(func() { CheckIn(cross(cur), 1, "bad") }))
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	stamp(400, 0)
	equal(t, "outside check-in window", revive(func() { CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a))) }))
	equal(t, "only organizer can reveal", revive(func() { Reveal(cross(cur), 1, code) }))
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(399, 0)
	equal(t, "outside reveal window", revive(func() { Reveal(cross(cur), 1, code) }))
	stamp(400, 0)
	equal(t, "incorrect reveal code", revive(func() { Reveal(cross(cur), 1, strings.Repeat("X", len(code))) }))
	equal(t, "reveal deadline not reached", revive(func() { Refund(cross(cur), 1) }))
	stamp(500, 0)
	equal(t, "outside reveal window", revive(func() { Reveal(cross(cur), 1, code) }))
}
func TestRefundFallback(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	a := testAddress("a")
	b := testAddress("b")
	for _, who := range []address{a, b} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(300, 0)
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	ba := balance(a)
	bb := balance(b)
	bh := balance(host)
	stamp(499, 0)
	equal(t, "reveal deadline not reached", revive(func() { Refund(cross(cur), 1) }))
	stamp(500, 0)
	Refund(cross(cur), 1)
	equal(t, ba+5, balance(a))
	equal(t, bb+5, balance(b))
	equal(t, bh, balance(host))
	equal(t, 1, reputations[string(host)].Unrevealed)
	equal(t, 0, reputations[string(a)].Attended)
	equal(t, 0, reputations[string(a)].Missed)
	testing.SetRealm(testing.NewUserRealm(host))
	equal(t, "event is closed", revive(func() { Reveal(cross(cur), 1, code) }))
	equal(t, "event is closed", revive(func() { Refund(cross(cur), 1) }))
	truth(t, strings.Contains(Render("event/1"), "refunded"))
	truth(t, strings.Contains(Render("person/"+string(host)), "Unrevealed: 1"))
}
func TestOrganizerPayoutAndNoAttendance(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 3, 5, 200, 300, 400, 500, "organizer", HashCode(1, code), len(code))
	a := testAddress("a")
	b := testAddress("b")
	for _, who := range []address{a, b} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(300, 0)
	CheckIn(cross(cur), 1, HashCheckIn(1, code, string(a)))
	ba := balance(a)
	bh := balance(host)
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(400, 0)
	Reveal(cross(cur), 1, code)
	equal(t, ba+5, balance(a))
	equal(t, bh+5, balance(host))
	setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 3, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(110, 5)
	Join(cross(cur), 1)
	bh = balance(host)
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(400, 0)
	Reveal(cross(cur), 1, code)
	equal(t, bh+5, balance(host))
}
func TestWaitlistDeadlinesAndCancel(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	a := testAddress("a")
	b := testAddress("b")
	for _, who := range []address{a, b} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(150, 0)
	ba := balance(a)
	Withdraw(cross(cur), 1)
	equal(t, ba+5, balance(a))
	equal(t, "reserved", events[0].Entries[1].State)
	testing.SetRealm(testing.NewUserRealm(b))
	stamp(200, 0)
	equal(t, "withdrawal closed", revive(func() { Withdraw(cross(cur), 1) }))
	equal(t, "only organizer can cancel", revive(func() { Cancel(cross(cur), 1) }))
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(200, 5)
	equal(t, "registration closed", revive(func() { Join(cross(cur), 1) }))
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(299, 0)
	bb := balance(b)
	Cancel(cross(cur), 1)
	equal(t, bb+5, balance(b))
	equal(t, "event is closed", revive(func() { Refund(cross(cur), 1) }))
	equal(t, "event is closed", revive(func() { Reveal(cross(cur), 1, code) }))
	equal(t, "event is closed", revive(func() { CheckIn(cross(cur), 1, HashCheckIn(1, code, string(host))) }))
	setup()
	testing.SetRealm(testing.NewUserRealm(host))
	Create(cross(cur), 1, "Workshop", "Build together", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	for _, who := range []address{a, b} {
		testing.SetRealm(testing.NewUserRealm(who))
		stamp(110, 5)
		Join(cross(cur), 1)
	}
	ba = balance(a)
	bb = balance(b)
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(299, 0)
	Cancel(cross(cur), 1)
	equal(t, ba+5, balance(a))
	equal(t, bb+5, balance(b))
}
func TestCreationValidation(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	for _, length := range []int{0, 15, 257} {
		equal(t, "code length must be 16 to 256 bytes", revive(func() {
			Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, "short"), length)
		}))
	}
	for _, rd := range []int64{400, 605201} {
		equal(t, "invalid reveal deadline", revive(func() {
			Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, rd, "split", HashCode(1, code), len(code))
		}))
	}
	equal(t, "invalid event text", revive(func() {
		Create(cross(cur), 1, "", "", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	}))
	equal(t, "invalid capacity or deposit", revive(func() {
		Create(cross(cur), 1, "Event", "", "Room", 0, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
	}))
	equal(t, "invalid schedule", revive(func() {
		Create(cross(cur), 1, "Event", "", "Room", 1, 5, 300, 200, 400, 500, "split", HashCode(1, code), len(code))
	}))
	equal(t, "invalid distribution rule", revive(func() {
		Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, 500, "bad", HashCode(1, code), len(code))
	}))
	equal(t, "invalid SHA256 commitment", revive(func() {
		Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, 500, "split", "bad", len(code))
	}))
	Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, 0, "", HashCode(1, code), len(code))
	equal(t, int64(86800), events[0].RevealDeadline)
	equal(t, "split", events[0].Rule)
}
func testAddress(s string) address { return chain.PackageAddress("gno.land/r/test/" + s) }
func equal(t *testing.T, a, b any) {
	t.Helper()
	if a != b {
		t.Fatalf("expected %v, got %v", a, b)
	}
}
func truth(t *testing.T, v bool) {
	t.Helper()
	if !v {
		t.Fatal("condition failed")
	}
}

func stamp(n, send int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(n, 0)
	ctx.OriginSend = nil
	if send > 0 {
		ctx.OriginSend = chain.NewCoins(chain.NewCoin("ugnot", send))
	}
	testing.SetContext(ctx)
}

// A hash conceals its preimage length: reject dishonest declarations at Reveal,
// and keep guests safe with the same Refund path instead of accepting a short code.
func TestDeclaredLengthAndClosedGuards(cur realm, t *testing.T) {
	host := setup()
	testing.SetRealm(testing.NewUserRealm(host))
	equal(t, "event ID changed; recompute commitment", revive(func() {
		Create(cross(cur), 2, "Event", "", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(2, code), len(code))
	}))
	for _, cap := range []int{0, 65} {
		equal(t, "invalid capacity or deposit", revive(func() {
			Create(cross(cur), 1, "Event", "", "Room", cap, 5, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
		}))
	}
	for _, amount := range []int64{0, 1000000001} {
		equal(t, "invalid capacity or deposit", revive(func() {
			Create(cross(cur), 1, "Event", "", "Room", 1, amount, 200, 300, 400, 500, "split", HashCode(1, code), len(code))
		}))
	}
	Create(cross(cur), 1, "Event", "", "Room", 1, 5, 200, 300, 400, 500, "split", HashCode(1, "short"), 16)
	a := testAddress("a")
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(110, 5)
	Join(cross(cur), 1)
	equal(t, "already registered", revive(func() { Join(cross(cur), 1) }))
	testing.SetRealm(testing.NewUserRealm(host))
	stamp(400, 0)
	equal(t, "incorrect code length", revive(func() { Reveal(cross(cur), 1, "short") }))
	stamp(500, 0)
	ba := balance(a)
	Refund(cross(cur), 1)
	equal(t, ba+5, balance(a))
	equal(t, "event is closed", revive(func() { Cancel(cross(cur), 1) }))
	equal(t, "event is closed", revive(func() { Withdraw(cross(cur), 1) }))
	testing.SetRealm(testing.NewUserRealm(a))
	stamp(110, 5)
	equal(t, "event is closed", revive(func() { Join(cross(cur), 1) }))
}
