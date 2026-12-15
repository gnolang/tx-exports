package kimchicall

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	board "gno.land/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v9"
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
// confirms the current round, then moves block time into the next round.
func confirmRound(cur realm, btcUpbit int64) int64 {
	var id int64
	for _, r := range []address{rep1, rep2} {
		testing.SetRealm(testing.NewUserRealm(r))
		id = board.Submit(cross(cur), payload(btcUpbit))
	}
	testing.SkipHeights(board.RoundSeconds / 5)
	return id
}

func skipRounds(n int64) { testing.SkipHeights(n * board.RoundSeconds / 5) }

func TestCallLifecycle(cur realm, t *testing.T) {
	// nothing confirmed yet: no call can be opened
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no confirmed premium", func() { Open(cross(cur), "BTC", "upbit", true) })
	uassert.AbortsContains(t, cur, "venue must be upbit or bithumb", func() { Open(cross(cur), "BTC", "binance", true) })
	uassert.AbortsContains(t, cur, "unknown coin DOGE", func() { Open(cross(cur), "DOGE", "upbit", true) })

	testing.SetRealm(testing.NewUserRealm(admin))
	board.AddReporter(cross(cur), rep1, "rep1", "test")
	board.AddReporter(cross(cur), rep2, "rep2", "test")

	base := confirmRound(cur, 142_800_000) // +2.00%, block time is now in base+1

	testing.SetRealm(testing.NewUserRealm(alice))
	up := Open(cross(cur), "BTC", "upbit", true)
	testing.SetRealm(testing.NewUserRealm(bob))
	down := Open(cross(cur), "BTC", "upbit", false)
	target := base + 1 + Horizon

	// the same player cannot hedge with the opposite call on the same coin
	uassert.AbortsContains(t, cur, "you already have an open call on BTC", func() { Open(cross(cur), "BTC", "upbit", true) })
	uassert.AbortsContains(t, cur, "you already have an open call on BTC", func() { Open(cross(cur), "BTC", "bithumb", true) })
	// coins sent with a call are refused
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	uassert.AbortsContains(t, cur, "takes no coins", func() { Open(cross(cur), "ETH", "upbit", true) })
	testing.SetOriginSend(nil)

	// the target round has not ended
	uassert.AbortsContains(t, cur, "has not ended yet", func() { Settle(cross(cur), up) })

	// rounds base+1 .. target, the premium rises to +3.00% in the target round
	for r := base + 1; r < target; r++ {
		confirmRound(cur, 142_800_000)
	}
	uassert.Equal(t, target, confirmRound(cur, 144_200_000))

	// block time is past the target round now; anyone can settle
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "won", Settle(cross(cur), up))
	// the same Settle swept bob's ended call too
	uassert.Equal(t, "lost", State(down))
	uassert.Equal(t, 1, Points(alice))
	uassert.Equal(t, -1, Points(bob), "a loss costs a point")
	uassert.AbortsContains(t, cur, "call already won", func() { Settle(cross(cur), up) })

	page := Render("")
	uassert.True(t, strings.Contains(page, "+3.00%"), "result must show")
	uassert.True(t, strings.Contains(page, "| won |"))
	uassert.True(t, strings.Contains(page, "$help&func=Open&asset=BTC&venue=upbit&up=true"), "action link")
}

func TestStaleBoardAndVoid(cur realm, t *testing.T) {
	// each test starts from the same block time while realm state carries
	// over; jump 50 rounds past the last confirmed one so the board is stale
	skipRounds(50)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "has no confirmed premium", func() { Open(cross(cur), "BTC", "upbit", true) })
	// while calls are closed the page offers no call links
	closed := Render("")
	uassert.False(t, strings.Contains(closed, "func=Open"), "no call links while closed")
	uassert.True(t, strings.Contains(closed, "The links come back when the board confirms a round."))

	// a fresh round lets a call open; a target round that ends without
	// quorum voids the call
	confirmRound(cur, 142_800_000)
	uassert.True(t, strings.Contains(Render(""), "func=Open"), "links are back once a round is confirmed")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Open(cross(cur), "ETH", "bithumb", false)
	skipRounds(Horizon + 1)
	uassert.Equal(t, "void", Settle(cross(cur), id))
	uassert.Equal(t, "void", State(id))
}

func TestMaxOpenAndAutoSettle(cur realm, t *testing.T) {
	skipRounds(100)
	confirmRound(cur, 142_800_000)
	testing.SetRealm(testing.NewUserRealm(bob))
	first := Open(cross(cur), "XRP", "upbit", true)
	Open(cross(cur), "ETH", "bithumb", true)
	Open(cross(cur), "SOL", "upbit", false)
	uassert.AbortsContains(t, cur, "open calls; wait for one to end", func() { Open(cross(cur), "BTC", "upbit", true) })

	// confirm rounds until the calls' target round has ended; the next Open
	// settles them first, so a losing call cannot be left open to dodge it
	for k := int64(0); k <= Horizon+1; k++ {
		confirmRound(cur, 142_800_000)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.NotAborts(t, cur, func() { Open(cross(cur), "XRP", "upbit", true) })
	// XRP did not move in any round: the call is flat
	uassert.Equal(t, "flat", State(first))
}

func TestSweepSettlesAnyonesEndedCalls(cur realm, t *testing.T) {
	skipRounds(300)
	confirmRound(cur, 142_800_000)
	testing.SetRealm(testing.NewUserRealm(alice))
	parked := Open(cross(cur), "SOL", "upbit", true)
	for k := int64(0); k <= Horizon; k++ {
		confirmRound(cur, 142_800_000)
	}
	// alice never settles; bob's next Open settles her ended call
	testing.SetRealm(testing.NewUserRealm(bob))
	Open(cross(cur), "ETH", "upbit", true)
	uassert.Equal(t, "flat", State(parked), "SOL did not move: flat, settled by someone else")
	page := Render("player/" + alice.String())
	uassert.True(t, strings.Contains(page, "flat at"), "player page shows the result")
	uassert.True(t, strings.Contains(Render("player/g1nobody"), "Player not found"))
}
