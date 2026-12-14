package kimchicall

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	board "gno.land/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v1"
)

const admin address = "g1prz2qtaxepassstanjpefj6udlwd4tzthealkc"

var (
	rep1  = testutils.TestAddress("rep1")
	rep2  = testutils.TestAddress("rep2")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func payload(btcUpbit int64) string {
	now := strconv.FormatInt(time.Now().Unix(), 10)
	return "t=" + now + ";fx=14000000;usdt=141400" +
		";BTC=" + strconv.FormatInt(btcUpbit*100, 10) + ",14266000000,100000000000" +
		";ETH=420000000,420100000,3000000000;XRP=300000,300100,2100000;SOL=20000000,20010000,140000000"
}

// confirmRound has two reporters report BTC on Upbit at btcUpbit won, which
// confirms the current round, then moves to the next round.
func confirmRound(cur realm, btcUpbit int64) {
	for _, r := range []address{rep1, rep2} {
		testing.SetRealm(testing.NewUserRealm(r))
		board.Submit(cross(cur), payload(btcUpbit))
	}
	testing.SkipHeights(board.RoundSeconds / 5)
}

func TestCallLifecycle(cur realm, t *testing.T) {
	// nothing confirmed yet: no call can be opened
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no confirmed premium", func() { Open(cross(cur), "BTC", "upbit", true) })

	testing.SetRealm(testing.NewUserRealm(admin))
	board.AddReporter(cross(cur), rep1, "rep1", "test")
	board.AddReporter(cross(cur), rep2, "rep2", "test")

	confirmRound(cur, 142_800_000) // +2.00%
	base := board.LatestRound()

	testing.SetRealm(testing.NewUserRealm(alice))
	up := Open(cross(cur), "BTC", "upbit", true)
	testing.SetRealm(testing.NewUserRealm(bob))
	down := Open(cross(cur), "BTC", "upbit", false)

	// too early: the target round is not confirmed
	uassert.AbortsContains(t, cur, "is not confirmed yet", func() { Settle(cross(cur), up) })

	// three more confirmed rounds, the premium rises to +3.00% on the last
	confirmRound(cur, 142_800_000)
	confirmRound(cur, 142_800_000)
	confirmRound(cur, 144_200_000)
	uassert.Equal(t, base+Horizon, board.LatestRound())

	// anyone can settle
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "won", Settle(cross(cur), up))
	uassert.Equal(t, "lost", Settle(cross(cur), down))
	uassert.Equal(t, 1, Points(alice))
	uassert.Equal(t, 0, Points(bob))
	uassert.AbortsContains(t, cur, "call already won", func() { Settle(cross(cur), up) })

	page := Render("")
	uassert.True(t, strings.Contains(page, "+3.00%"), "result must show")
	uassert.True(t, strings.Contains(page, "| won |"))
}

func TestStaleBoardAndVoid(cur realm, t *testing.T) {
	// each test starts from the same block time while realm state carries
	// over; jump 50 rounds past the last confirmed one so the board is stale
	testing.SkipHeights(50 * board.RoundSeconds / 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no fresh confirmed round", func() { Open(cross(cur), "BTC", "upbit", true) })

	// a fresh round lets a call open; if its target round is never
	// confirmed the call is voided after VoidAfter rounds
	confirmRound(cur, 142_800_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Open(cross(cur), "ETH", "bithumb", false)
	testing.SkipHeights((Horizon + VoidAfter + 1) * board.RoundSeconds / 5)
	uassert.Equal(t, "void", Settle(cross(cur), id))
	uassert.Equal(t, "void", State(id))
}

func TestMaxOpen(cur realm, t *testing.T) {
	// each test starts from the same block time while realm state carries
	// over, so move past the rounds the earlier tests used
	testing.SkipHeights(100 * board.RoundSeconds / 5)
	confirmRound(cur, 142_800_000)
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < MaxOpen; i++ {
		Open(cross(cur), "XRP", "upbit", true)
	}
	uassert.AbortsContains(t, cur, "settle an open call first", func() { Open(cross(cur), "XRP", "upbit", true) })
}
