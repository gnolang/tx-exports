package quester

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Unit tests cover the pure logic and the state flow: points math, day
// math, RPS and spin math, create, stake and unstake, referrals,
// check-in, play, streak reset, tickets, spins, leaderboards, draw,
// end season. The live send and banker moves are not covered here. A unit
// test cannot be a tx origin, so those run in
// filetests/z0_quester_filetest.gno instead.
//
// Note: tests in one package share realm state, so every test creates
// its own season and uses the returned id, never a hardcoded 0.
//
// noReferrer is the empty address passed to Stake for no referrer.
var noReferrer address

// findPickHeight returns a height in [from, until) whose chain pick is want.
func findPickHeight(t *testing.T, want int, from int64, until int64) int64 {
	for h := from; h < until; h++ {
		if chainPick(h) == want {
			return h
		}
	}
	panic("no height picks the wanted value")
}

// findSpinHeight returns a height at or after from whose spin prize is want.
func findSpinHeight(t *testing.T, want int64, from int64) int64 {
	for h := from; h < from+1000000; h++ {
		if spinDraw(h) == want {
			return h
		}
	}
	panic("no spin height found")
}

func TestCalcPoints(cur realm, t *testing.T) {
	uassert.Equal(t, int64(110), calcPoints(1), "streak 1 pays 110")
	uassert.Equal(t, int64(150), calcPoints(5), "streak 5 pays 150")
	uassert.Equal(t, int64(190), calcPoints(9), "streak 9 pays 190")
	uassert.Equal(t, int64(200), calcPoints(10), "streak 10 caps at 200")
	uassert.Equal(t, int64(200), calcPoints(50), "streak 50 stays capped at 200")
}

func TestDayIndex(cur realm, t *testing.T) {
	uassert.Equal(t, int64(-1), dayIndex(999, 1000), "before start is -1")
	uassert.Equal(t, int64(0), dayIndex(1000, 1000), "start height is day 0")
	uassert.Equal(t, int64(0), dayIndex(1099, 1000), "last block of day 0")
	uassert.Equal(t, int64(1), dayIndex(1100, 1000), "day 1 starts at +100")
	uassert.Equal(t, int64(2), dayIndex(1250, 1000), "day 2")
}

func TestChainPickRange(cur realm, t *testing.T) {
	for h := int64(1000); h < 2000; h++ {
		p := chainPick(h)
		uassert.True(t, p >= 0 && p <= 2, "pick is 0 to 2")
	}
	uassert.Equal(t, chainPick(1000), chainPick(1000), "same height, same pick")
	seen := map[int]bool{}
	for h := int64(1000); h < 1100; h++ {
		seen[chainPick(h)] = true
	}
	uassert.Equal(t, 3, len(seen), "all three picks show up in one day")
}

func TestRpsOutcome(cur realm, t *testing.T) {
	// rock 0, paper 1, scissors 2. Same pick draws, the next pick wins.
	uassert.Equal(t, 0, rpsOutcome(0, 0), "rock vs rock draws")
	uassert.Equal(t, -1, rpsOutcome(0, 1), "rock vs paper loses")
	uassert.Equal(t, 1, rpsOutcome(0, 2), "rock vs scissors wins")
	uassert.Equal(t, 1, rpsOutcome(1, 0), "paper vs rock wins")
	uassert.Equal(t, 0, rpsOutcome(1, 1), "paper vs paper draws")
	uassert.Equal(t, -1, rpsOutcome(1, 2), "paper vs scissors loses")
	uassert.Equal(t, -1, rpsOutcome(2, 0), "scissors vs rock loses")
	uassert.Equal(t, 1, rpsOutcome(2, 1), "scissors vs paper wins")
	uassert.Equal(t, 0, rpsOutcome(2, 2), "scissors vs scissors draws")
}

func TestRpsBonus(cur realm, t *testing.T) {
	uassert.Equal(t, int64(30), rpsBonus(1), "win pays 30")
	uassert.Equal(t, int64(10), rpsBonus(0), "draw pays 10")
	uassert.Equal(t, int64(0), rpsBonus(-1), "loss pays 0")
}

func TestSpinDrawWeights(cur realm, t *testing.T) {
	// Prizes are 30 GNOT at 1 percent, 20 at 5, 10 at 10, empty 84.
	// Over 10000 heights the counts must land close to those weights,
	// and the expected payout must stay small, about 2.3 GNOT per spin.
	counts := map[int64]int{}
	total := int64(0)
	for h := int64(1000); h < 11000; h++ {
		prize := spinDraw(h)
		uassert.True(t, prize == 0 || prize == 10_000_000 || prize == 20_000_000 || prize == 30_000_000, "prize is 0, 10, 20 or 30 GNOT")
		counts[prize]++
		total += prize
	}
	uassert.True(t, counts[0] >= 8000 && counts[0] <= 8800, "empty is about 84 percent")
	uassert.True(t, counts[10_000_000] >= 700 && counts[10_000_000] <= 1300, "10 GNOT is about 10 percent")
	uassert.True(t, counts[20_000_000] >= 300 && counts[20_000_000] <= 700, "20 GNOT is about 5 percent")
	uassert.True(t, counts[30_000_000] >= 0 && counts[30_000_000] <= 300, "30 GNOT is about 1 percent")
	expected := total / 10000
	uassert.True(t, expected >= 1_500_000 && expected <= 3_100_000, "expected payout about 2.3 GNOT per spin")
	uassert.Equal(t, spinDraw(1000), spinDraw(1000), "same height, same prize")
}

func TestCreateSeason(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	id := createSeason("Alpha", 2, 5_000_000, creator, 1000)
	info := GetSeason(id)
	uassert.Equal(t, "Alpha", info.Name, "name")
	uassert.Equal(t, creator, info.Creator, "creator")
	uassert.Equal(t, int64(1000), info.StartHeight, "start height")
	uassert.Equal(t, int64(1200), info.EndHeight, "end height is start plus days")
	uassert.Equal(t, int64(5_000_000), info.Pot, "pot")
	uassert.Equal(t, false, info.Ended, "not ended")
	uassert.Equal(t, int64(0), info.Tickets, "no tickets yet")
	uassert.Equal(t, id, LatestSeasonID(), "latest is this season")

	id2 := createSeason("Beta", 7, 1_000_000, creator, 2000)
	uassert.Equal(t, id+1, id2, "ids grow by one")
	uassert.Equal(t, id2, LatestSeasonID(), "latest is the new season")

	uassert.PanicsWithMessage(t, cur, "name required", func() {
		createSeason("", 2, 1000, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "days must be at least 1", func() {
		createSeason("Nope", 0, 1000, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "pot must be positive", func() {
		createSeason("Nope", 2, 0, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		GetSeason(9999)
	})
}

func TestStakeUnstake(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	stake(id, alice, noReferrer)
	uassert.Equal(t, true, GetPlayer(id, alice).Staked, "staked")
	uassert.Equal(t, "", GetPlayer(id, alice).Referrer.String(), "no referrer")

	uassert.PanicsWithMessage(t, cur, "already staked", func() {
		stake(id, alice, noReferrer)
	})

	unstake(id, alice)
	uassert.Equal(t, false, GetPlayer(id, alice).Staked, "unstaked")

	uassert.PanicsWithMessage(t, cur, "not staked", func() {
		unstake(id, alice)
	})

	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		stake(9999, alice, noReferrer)
	})
}

func TestStakeAfterEnd(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 1, 5_000_000, creator, 1000)
	endSeason(id, 1100)

	uassert.PanicsWithMessage(t, cur, "season ended", func() {
		stake(id, alice, noReferrer)
	})
}

func TestCheckInFlow(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Streak, "streak 1 on first check-in")
	uassert.Equal(t, int64(1), p.Longest, "longest 1")
	uassert.Equal(t, calcPoints(1), p.Points, "base points only, no bonus")
	uassert.Equal(t, int64(1), p.SpinCredits, "check-in grants 1 spin credit")
	uassert.Equal(t, int64(0), p.Tickets, "check-in grants no ticket")
	uassert.Equal(t, int64(-1), p.LastSpinPrize, "never spun yet")

	uassert.PanicsWithMessage(t, cur, "already checked in today", func() {
		checkIn(id, alice, 1050)
	})

	checkIn(id, alice, 1100)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(2), p.Streak, "streak 2 on day 1")
	uassert.Equal(t, calcPoints(1)+calcPoints(2), p.Points, "points add up across days")
	uassert.Equal(t, int64(2), p.SpinCredits, "one credit per day")

	checkIn(id, alice, 1400)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Streak, "missed days reset the streak")
	uassert.Equal(t, int64(2), p.Longest, "longest stays 2 after reset")
}

func TestCheckInSeasonOver(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 1, 5_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "season over", func() {
		checkIn(id, alice, 1100)
	})

	uassert.PanicsWithMessage(t, cur, "season not started", func() {
		checkIn(id, alice, 999)
	})

	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		checkIn(9999, alice, 1000)
	})
}

func TestCheckInReferrer(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	stake(id, alice, bob)
	checkIn(id, alice, 1000)
	uassert.Equal(t, calcPoints(1), GetPlayer(id, alice).Points, "alice base points")
	uassert.Equal(t, calcPoints(1)/10, GetPlayer(id, bob).Points, "bob gets 10 percent of base points")
	uassert.Equal(t, int64(0), GetPlayer(id, bob).Streak, "bonus creates no streak for the referrer")
}

func TestPlayRPSFlow(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	// Day 0: chain picks rock at height 1000, paper wins.
	pick, outcome := playRPS(id, alice, 1, 1000)
	uassert.Equal(t, chainPick(1000), pick, "pick matches the height seed")
	uassert.Equal(t, rpsOutcome(1, chainPick(1000)), outcome, "outcome matches the picks")
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(0), p.Streak, "RPS does not touch the streak")
	uassert.Equal(t, int64(0), p.Longest, "RPS does not touch the longest streak")
	uassert.Equal(t, rpsBonus(outcome), p.Points, "bonus only, no base points")
	uassert.Equal(t, int64(chainPick(1000)), p.LastChainPick, "last chain pick recorded")
	uassert.Equal(t, int64(outcome), p.LastOutcome, "last outcome recorded")
	uassert.Equal(t, int64(0), p.LastChainPick, "chain picked rock at height 1000")
	uassert.Equal(t, int64(1), p.LastOutcome, "paper beats rock, a win")
	if outcome == 1 {
		uassert.Equal(t, int64(1), p.Tickets, "win grants 1 ticket")
	} else {
		uassert.Equal(t, int64(0), p.Tickets, "no ticket without a win")
	}

	uassert.PanicsWithMessage(t, cur, "already played today", func() {
		playRPS(id, alice, 0, 1050)
	})

	pick2, outcome2 := playRPS(id, alice, 0, 1100)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(0), p.Streak, "still no streak from RPS on day 1")
	uassert.Equal(t, rpsBonus(outcome)+rpsBonus(outcome2), p.Points, "bonuses add up across days")
	uassert.Equal(t, int64(pick2), p.LastChainPick, "last chain pick updated")
	uassert.Equal(t, int64(outcome2), p.LastOutcome, "last outcome updated")

	// CheckIn on the same days is independent of the RPS daily limit.
	checkIn(id, alice, 1100)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Streak, "check-in owns the streak")
	uassert.Equal(t, rpsBonus(outcome)+rpsBonus(outcome2)+calcPoints(1), p.Points, "check-in adds base points on top")
}

func TestPlayRPSWin(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	h := findPickHeight(t, 2, 1000, 1100) // chain picks scissors
	pick, outcome := playRPS(id, alice, 0, h) // rock beats scissors
	uassert.Equal(t, 2, pick, "chain picked scissors")
	uassert.Equal(t, 1, outcome, "rock beats scissors, a win")
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Tickets, "win grants 1 ticket")
	uassert.Equal(t, int64(1), GetSeason(id).Tickets, "season holds 1 ticket entry")
	uassert.Equal(t, int64(30), p.Points, "30 win bonus only, no base points")
	uassert.Equal(t, int64(0), p.Streak, "win adds no streak")
}

func TestPlayRPSDraw(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	h := findPickHeight(t, 1, 1000, 1100) // chain picks paper
	pick, outcome := playRPS(id, alice, 1, h) // paper vs paper
	uassert.Equal(t, 1, pick, "chain picked paper")
	uassert.Equal(t, 0, outcome, "same pick draws")
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(0), p.Tickets, "draw grants no ticket")
	uassert.Equal(t, int64(10), p.Points, "10 draw bonus only, no base points")
}

func TestPlayRPSLoss(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	h := findPickHeight(t, 1, 1000, 1100) // chain picks paper
	pick, outcome := playRPS(id, alice, 0, h) // rock vs paper
	uassert.Equal(t, 1, pick, "chain picked paper")
	uassert.Equal(t, -1, outcome, "rock vs paper loses")
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(0), p.Tickets, "loss grants no ticket")
	uassert.Equal(t, int64(0), p.Points, "no points on a loss")
}

func TestPlayRPSInvalidChoice(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "invalid choice", func() {
		playRPS(id, alice, 3, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "invalid choice", func() {
		playRPS(id, alice, -1, 1000)
	})
	// No state changed: a valid play still works after the rejected ones.
	playRPS(id, alice, 0, 1000)
	uassert.Equal(t, int64(0), GetPlayer(id, alice).LastOutcome, "rock vs rock draws, valid play after invalid choice")
	uassert.Equal(t, int64(10), GetPlayer(id, alice).Points, "draw bonus only")
}

func TestPlayRPSStakedBonus(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)
	stake(id, alice, noReferrer)

	h := findPickHeight(t, 2, 1000, 1100) // chain picks scissors
	playRPS(id, alice, 0, h)              // rock beats scissors, a win
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Tickets, "staked win gives 1 ticket, same as unstaked")
	uassert.Equal(t, int64(30), p.Points, "30 win bonus only")

	st := mustSeason(id)
	uassert.Equal(t, 1, len(st.tickets), "season holds 1 ticket entry")
	uassert.Equal(t, int64(1), GetSeason(id).Tickets, "season ticket count is 1")
}

func TestPlayRPSSeasonOver(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 1, 5_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "season over", func() {
		playRPS(id, alice, 0, 1100)
	})

	uassert.PanicsWithMessage(t, cur, "season not started", func() {
		playRPS(id, alice, 0, 999)
	})

	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		playRPS(9999, alice, 0, 1000)
	})
}

func TestReferrerBonus(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	stake(id, alice, bob)
	uassert.Equal(t, bob, GetPlayer(id, alice).Referrer, "referrer recorded")

	h := findPickHeight(t, 2, 1000, 1100) // chain picks scissors
	playRPS(id, alice, 0, h)              // rock beats scissors, a win
	uassert.Equal(t, int64(30), GetPlayer(id, alice).Points, "alice earned the win bonus only")
	uassert.Equal(t, int64(3), GetPlayer(id, bob).Points, "bob gets 10 percent of the win bonus")
	uassert.Equal(t, int64(0), GetPlayer(id, bob).Streak, "bonus creates no streak for the referrer")

	_, outcome2 := playRPS(id, alice, 0, h+100)
	earned2 := rpsBonus(outcome2)
	uassert.Equal(t, int64(30)+earned2, GetPlayer(id, alice).Points, "alice points after day 1")
	uassert.Equal(t, (int64(30)+earned2)/10, GetPlayer(id, bob).Points, "bob bonus tracks total RPS bonus points")
}

func TestReferrerSetOnce(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	stake(id, alice, bob)
	unstake(id, alice)
	stake(id, alice, carol)
	uassert.Equal(t, bob, GetPlayer(id, alice).Referrer, "first referrer wins")

	uassert.PanicsWithMessage(t, cur, "cannot refer yourself", func() {
		stake(id, carol, carol)
	})
}

func TestSpinCreditFirst(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 100_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1000, 0)
	})

	checkIn(id, alice, 1000)
	uassert.Equal(t, int64(1), GetPlayer(id, alice).SpinCredits, "1 credit before spin")

	h := findSpinHeight(t, 10_000_000, 1100)
	prize := spin(id, alice, h, 0)
	uassert.Equal(t, int64(10_000_000), prize, "spin pays the 10 GNOT prize")
	uassert.Equal(t, spinDraw(h), prize, "spin matches the height seed")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).SpinCredits, "spin spends the credit")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).Tickets, "credit spin spends no ticket")
	uassert.Equal(t, int64(10_000_000), GetPlayer(id, alice).LastSpinPrize, "last spin prize recorded")
	uassert.Equal(t, int64(90_000_000), GetSeason(id).Pot, "pot pays the prize")
}

func TestSpinPaid(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 100_000_000, creator, 1000)

	// No credits, no tickets: a paid spin still works, and the 5 GNOT
	// goes into the pot before the draw.
	h := findSpinHeight(t, 10_000_000, 1100)
	prize := spin(id, alice, h, 5_000_000)
	uassert.Equal(t, int64(10_000_000), prize, "paid spin pays the 10 GNOT prize")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).SpinCredits, "paid spin spends no credit")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).Tickets, "paid spin spends no ticket")
	uassert.Equal(t, int64(10_000_000), GetPlayer(id, alice).LastSpinPrize, "last spin prize recorded")
	uassert.Equal(t, int64(95_000_000), GetSeason(id).Pot, "pot grows by 5 GNOT, then pays the 10 GNOT prize")

	// A paid empty spin leaves the pot 5 GNOT bigger.
	he := findSpinHeight(t, 0, 1200)
	prize = spin(id, alice, he, 5_000_000)
	uassert.Equal(t, int64(0), prize, "empty paid spin pays 0")
	uassert.Equal(t, int64(100_000_000), GetSeason(id).Pot, "empty paid spin grows the pot by 5 GNOT")
}

func TestSpinPaidRequiresExact5GNOT(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 100_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1000, 0)
	})
	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1000, 4_000_000)
	})
	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1000, 4_999_999)
	})
	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1000, 10_000_000)
	})
	uassert.Equal(t, int64(100_000_000), GetSeason(id).Pot, "rejected spins leave the pot alone")

	// Spend the only credit, then the next spin needs 5 GNOT again.
	checkIn(id, alice, 1000)
	spin(id, alice, findSpinHeight(t, 0, 1100), 0)
	uassert.PanicsWithMessage(t, cur, "spin costs exactly 5 GNOT", func() {
		spin(id, alice, 1200, 0)
	})
}

func TestSpinCreditRejectsPayment(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 100_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	uassert.PanicsWithMessage(t, cur, "free spin sends no coins", func() {
		spin(id, alice, 1100, 5_000_000)
	})
	uassert.Equal(t, int64(1), GetPlayer(id, alice).SpinCredits, "rejected spin keeps the credit")
	uassert.Equal(t, int64(100_000_000), GetSeason(id).Pot, "rejected spin leaves the pot alone")

	// The free spin still works after the rejected one.
	prize := spin(id, alice, findSpinHeight(t, 0, 1100), 0)
	uassert.Equal(t, int64(0), prize, "free spin works after the rejected payment")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).SpinCredits, "free spin spends the credit")
}

func TestSpinNeverConsumesTickets(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 100_000_000, creator, 1000)

	// Win an RPS game for a ticket, no check-in, so no spin credits.
	h := findPickHeight(t, 2, 1000, 1100) // chain picks scissors
	playRPS(id, alice, 0, h)              // rock beats scissors, a win
	uassert.Equal(t, int64(1), GetPlayer(id, alice).Tickets, "1 ticket before spin")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).SpinCredits, "no credits")
	before := GetSeason(id).Tickets

	hs := findSpinHeight(t, 0, 1100)
	prize := spin(id, alice, hs, 5_000_000)
	uassert.Equal(t, int64(0), prize, "empty paid spin pays 0")
	uassert.Equal(t, int64(1), GetPlayer(id, alice).Tickets, "paid spin never spends a ticket")
	uassert.Equal(t, before, GetSeason(id).Tickets, "ticket stays in the draw pool")
	uassert.Equal(t, int64(105_000_000), GetSeason(id).Pot, "paid spin grows the pot by 5 GNOT")
}

func TestSpinPotGuard(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	// A 5 GNOT pot cannot cover any prize, 10 GNOT is the smallest.
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	h := findSpinHeight(t, 10_000_000, 1100)
	prize := spin(id, alice, h, 0)
	uassert.Equal(t, int64(0), prize, "pot too small turns the prize into empty")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).LastSpinPrize, "guarded spin records 0")
	uassert.Equal(t, int64(5_000_000), GetSeason(id).Pot, "pot untouched by the guarded spin")
	uassert.Equal(t, int64(0), GetPlayer(id, alice).SpinCredits, "the spin still spends the credit")

	// A paid spin into a small pot can top it up enough to pay: pot 5
	// plus the paid 5 is 10, which covers the 10 GNOT prize.
	prize = spin(id, alice, findSpinHeight(t, 10_000_000, 1200), 5_000_000)
	uassert.Equal(t, int64(10_000_000), prize, "paid 5 GNOT tops the pot up to cover the prize")
	uassert.Equal(t, int64(0), GetSeason(id).Pot, "pot pays out in full")
}

func TestDrawWinners(cur realm, t *testing.T) {
	a := testutils.TestAddress("a")
	b := testutils.TestAddress("b")
	c := testutils.TestAddress("c")
	d := testutils.TestAddress("d")
	tickets := []address{a, a, b, b, c, d}

	first := drawWinners(tickets, 5000, 3)
	second := drawWinners(tickets, 5000, 3)
	uassert.Equal(t, 3, len(first), "draws 3 winners")
	uassert.Equal(t, len(second), len(first), "same seed, same count")
	for i := range first {
		uassert.Equal(t, second[i], first[i], "same seed, same winners")
	}
	seen := map[string]bool{}
	for _, w := range first {
		uassert.Equal(t, false, seen[w.String()], "winners are distinct")
		seen[w.String()] = true
	}

	one := drawWinners([]address{a, a, a}, 5000, 3)
	uassert.Equal(t, 1, len(one), "one holder means one winner")
	uassert.Equal(t, a, one[0], "the only holder wins")

	none := drawWinners([]address{}, 5000, 3)
	uassert.Equal(t, 0, len(none), "no tickets means no winners")
}

func TestEndSeason(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := createSeason("Alpha", 2, 9_000_000, creator, 1000)
	// Tickets come from RPS wins only, so force wins on both days.
	hw := findPickHeight(t, 2, 1000, 1100) // chain picks scissors
	playRPS(id, alice, 0, hw)              // rock beats scissors, a win
	hw2 := findPickHeight(t, 2, 1001, 1100)
	playRPS(id, bob, 0, hw2) // rock beats scissors, a win
	hw3 := findPickHeight(t, 2, 1100, 1200)
	playRPS(id, alice, 0, hw3) // rock beats scissors, a win on day 1
	uassert.Equal(t, int64(3), GetSeason(id).Tickets, "alice 2 tickets, bob 1")

	uassert.PanicsWithMessage(t, cur, "season not over yet", func() {
		endSeason(id, 1199)
	})

	payments := endSeason(id, 1200)
	total := int64(0)
	for _, p := range payments {
		total += p.amount
	}
	uassert.Equal(t, int64(9_000_000), total, "payouts sum to the pot")
	uassert.Equal(t, 2, len(payments), "2 distinct ticket holders win")
	uassert.Equal(t, true, GetSeason(id).Ended, "season ended")
	uassert.Equal(t, len(payments), len(GetSeason(id).Winners), "winners recorded")

	uassert.PanicsWithMessage(t, cur, "season already ended", func() {
		endSeason(id, 1300)
	})
	uassert.PanicsWithMessage(t, cur, "season ended", func() {
		playRPS(id, alice, 0, 1300)
	})
	uassert.PanicsWithMessage(t, cur, "season ended", func() {
		checkIn(id, alice, 1300)
	})
}

func TestEndSeasonNoTickets(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	id := createSeason("Alpha", 1, 4_000_000, creator, 1000)
	payments := endSeason(id, 1100)
	uassert.Equal(t, 1, len(payments), "one payout with no tickets")
	uassert.Equal(t, creator, payments[0].to, "pot goes back to the creator")
	uassert.Equal(t, int64(4_000_000), payments[0].amount, "full pot back")
}

func TestLeaderboards(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	checkIn(id, alice, 1100)
	checkIn(id, alice, 1200)
	checkIn(id, bob, 1000)
	checkIn(id, carol, 1000)
	checkIn(id, carol, 1100)

	byPoints := LeaderboardPoints(id)
	uassert.Equal(t, 3, len(byPoints), "3 players ranked")
	uassert.Equal(t, alice, byPoints[0].User, "alice leads on points")
	uassert.Equal(t, calcPoints(1)+calcPoints(2)+calcPoints(3), byPoints[0].Points, "alice points add up")
	uassert.Equal(t, carol, byPoints[1].User, "carol second on points")
	uassert.Equal(t, bob, byPoints[2].User, "bob last on points")

	byStreak := LeaderboardStreaks(id)
	uassert.Equal(t, alice, byStreak[0].User, "alice leads on streak")
	uassert.Equal(t, int64(3), byStreak[0].Longest, "alice longest is 3")
}

func TestRender(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)
	checkIn(id, alice, 1000)
	playRPS(id, alice, 1, 1000)
	out := Render("")
	uassert.True(t, strings.Contains(out, "Quester Streak"), "render names the game")
	uassert.True(t, strings.Contains(out, "Alpha"), "render names the season")
	uassert.True(t, strings.Contains(out, "5000000"), "render shows the pot")
	uassert.True(t, strings.Contains(out, alice.String()), "render lists the player")
	uassert.True(t, strings.Contains(out, "rock paper scissors"), "render mentions the game")
	uassert.True(t, strings.Contains(out, "Check in"), "render mentions check-in")
	uassert.True(t, strings.Contains(out, "Spin"), "render mentions the spin")

	mine := Render("/" + alice.String())
	uassert.True(t, strings.Contains(mine, "points"), "user view shows points")
	uassert.True(t, strings.Contains(mine, "last game"), "user view shows the last game")
	uassert.True(t, strings.Contains(mine, "chain picked rock"), "user view shows the chain pick")

	none := Render("/" + testutils.TestAddress("nobody").String())
	uassert.True(t, strings.Contains(none, "No activity"), "user view handles strangers")
}
