package nauarch

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func bountyCount(b *Battle, seat int) int {
	n := 0
	for _, bt := range dailyBoard(today()) {
		if meets(bt.Kind, b, seat) {
			n++
		}
	}
	return n
}

func TestDailyBoardIsStableAndDistinct(t *testing.T) {
	for day := int64(0); day < 30; day++ {
		a, b := dailyBoard(day), dailyBoard(day)
		if len(a) != BountiesDaily {
			t.Fatalf("day %d has %d bounties", day, len(a))
		}
		seen := map[string]bool{}
		for i := range a {
			if a[i].Kind != b[i].Kind || seen[a[i].Kind] {
				t.Fatalf("day %d board is not stable and distinct", day)
			}
			seen[a[i].Kind] = true
		}
	}
}

func TestDuelLeagueOrdersByDuelWinsThenXP(t *testing.T) {
	x := &Standing{Addr: testutils.TestAddress("league-x"), XP: 50, DuelWins: 1}
	y := &Standing{Addr: testutils.TestAddress("league-y"), XP: 10, DuelWins: 2}
	z := &Standing{Addr: testutils.TestAddress("league-z"), XP: 90}
	list := rerank(nil, x, true)
	list = rerank(list, y, true)
	list = rerank(list, z, true)
	if len(list) != 2 || list[0] != y || list[1] != x {
		t.Fatal("duel league ranks duel wins first and skips captains without one")
	}
	byXP := rerank(rerank(rerank(nil, x, false), y, false), z, false)
	if byXP[0] != z || byXP[2] != y {
		t.Fatal("the season board ranks by XP")
	}
}

func TestBountiesSeasonAndPodium(cur realm, t *testing.T) {
	ivy := testutils.TestAddress("season-ivy")
	jon := testutils.TestAddress("season-jon")
	testing.SkipHeights(DaysPerSeason * BlocksPerDay)
	n := seasonNow()
	board := dailyBoard(today())
	beatNauarch(cur, t, ivy, 2)
	paid := 0
	for _, bt := range board {
		won := bt.Kind == "swift" || bt.Kind == "unscathed" || bt.Kind == "nauarch" || bt.Kind == "marksman"
		done := strings.Contains(BountiesJSON(ivy), `"kind":"`+bt.Kind+`","title":"`+bt.Title+`","note":"`+bt.Note+`","gold":10,"xp":25,"done_in":null`)
		if won == done {
			t.Fatalf("bounty %s: expected done=%v: %s", bt.Kind, won, BountiesJSON(ivy))
		}
		if won {
			paid++
		}
	}
	if paid > 0 && !strings.Contains(BountiesJSON(ivy), `"paid_gold":10}`) {
		t.Fatalf("a done mission says what it paid: %s", BountiesJSON(ivy))
	}
	st := standingOf(seasonOf(n), ivy)
	if st.Bounties != paid || st.Battles != 1 || st.XP <= XPWin {
		t.Fatalf("ivy's season standing: %+v", st)
	}
	if !strings.Contains(SeasonJSON(-1), `"account":"`+ivy.String()+`"`) || !strings.Contains(Render("season"), "Season "+strconv.Itoa(n)) {
		t.Fatalf("the season board is public: %s", SeasonJSON(-1))
	}
	testing.SetRealm(testing.NewUserRealm(ivy))
	uassert.AbortsWithMessage(t, cur, ErrSeasonOpen.Error(), func() { ClaimSeasonSkin(cross(cur), n) })
	uassert.AbortsWithMessage(t, cur, ErrSeasonOnly.Error(), func() { ClaimSkin(cross(cur), "season-gold") })
	testing.SkipHeights(DaysPerSeason * BlocksPerDay)
	place := -1
	for i, s := range seasonOf(n).ByXP {
		if s.Addr == ivy {
			place = i
		}
	}
	if place != 0 {
		t.Fatalf("ivy alone scored in a fresh season, so she leads it: place %d", place)
	}
	tid := ClaimSeasonSkin(cross(cur), n)
	if tid != "skin/"+PodiumSkins[place]+"/"+strconv.Itoa(n) || !owns(ivy, tid) {
		t.Fatalf("ivy takes the season colours: %s", tid)
	}
	uassert.AbortsWithMessage(t, cur, ErrSeasonClaimed.Error(), func() { ClaimSeasonSkin(cross(cur), n) })
	if !strings.Contains(SeasonJSON(n), `"claimed":["`) {
		t.Fatalf("the season lists who took its colours: %s", SeasonJSON(n))
	}
	EquipSkin(cross(cur), tid)
	if !strings.Contains(PlayerJSON(ivy), `"skin":"`+PodiumSkins[place]+`"`) {
		t.Fatal("season colours can be flown")
	}
	testing.SetRealm(testing.NewUserRealm(jon))
	uassert.AbortsWithMessage(t, cur, ErrNotOnPodium.Error(), func() { ClaimSeasonSkin(cross(cur), n) })
	if Render("season/"+strconv.Itoa(seasonNow()+1)) != notFound() {
		t.Fatal("future seasons are not found")
	}
}

func realmCoins() int64 {
	return banker.NewReadonlyBanker().GetCoins(chain.PackageAddress("gno.land" + home)).AmountOf("ugnot")
}

func coinsOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func deposit(cur realm, t *testing.T, from address, ugnot int64) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(from))
	testing.IssueCoins(chain.PackageAddress("gno.land"+home), chain.Coins{chain.NewCoin("ugnot", ugnot)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", ugnot)})
	DepositPrize(cross(cur))
	testing.SetOriginSend(nil)
}

func nextSeason() int {
	testing.SkipHeights(DaysPerSeason * BlocksPerDay)
	return seasonNow()
}

func TestSeasonPrizeIsFixedAheadAndPaidToProvenWinners(cur realm, t *testing.T) {
	sponsor := testutils.TestAddress("prize-sponsor")
	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.AbortsWithMessage(t, cur, ErrNoDeposit.Error(), func() { DepositPrize(cross(cur)) })
	fund, held := PrizeFund(), realmCoins()
	fund0, held0 := fund, held
	deposit(cur, t, sponsor, 10_000_001)
	if PrizeFund() != fund+10_000_001 || realmCoins() != held+10_000_001 {
		t.Fatalf("a deposit grows the fund and the realm's coins alike: fund %d coins %d", PrizeFund(), realmCoins())
	}
	n := seasonNow()
	uassert.AbortsWithMessage(t, cur, ownable.ErrUnauthorized.Error(), func() { AnnouncePrize(cross(cur), n+1, 6_000_001) })
	uassert.AbortsWithMessage(t, cur, ownable.ErrUnauthorized.Error(), func() { CancelPrize(cross(cur), n+1) })
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	uassert.AbortsWithMessage(t, cur, ErrPrizeLate.Error(), func() { AnnouncePrize(cross(cur), n, 6_000_001) })
	uassert.AbortsWithMessage(t, cur, ErrPrizeLate.Error(), func() { AnnouncePrize(cross(cur), n+PrizeAhead+1, 6_000_001) })
	uassert.AbortsWithMessage(t, cur, ErrPrizeAmount.Error(), func() { AnnouncePrize(cross(cur), n+1, 0) })
	uassert.AbortsWithMessage(t, cur, ErrPrizeFund.Error(), func() { AnnouncePrize(cross(cur), n+1, PrizeFund()+1) })
	uassert.AbortsWithMessage(t, cur, ErrNoPrize.Error(), func() { CancelPrize(cross(cur), n+1) })
	AnnouncePrize(cross(cur), n+2, 1_000_000)
	CancelPrize(cross(cur), n+2)
	if PrizeFund() != fund+10_000_001 {
		t.Fatalf("a prize withdrawn before its season returns to the fund: %d", PrizeFund())
	}
	AnnouncePrize(cross(cur), n+1, 6_000_001)
	uassert.AbortsWithMessage(t, cur, ErrPrizeSet.Error(), func() { AnnouncePrize(cross(cur), n+1, 1) })
	if PrizeFund() != fund+4_000_000 || !strings.Contains(SeasonJSON(n+1), `"prize":6000001,"prize_paid":false`) {
		t.Fatalf("an announced prize is reserved and public: fund %d %s", PrizeFund(), SeasonJSON(n+1))
	}
	if nextSeason() != n+1 {
		t.Fatal("the prize season is open")
	}
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	uassert.AbortsWithMessage(t, cur, ErrPrizeKept.Error(), func() { CancelPrize(cross(cur), n+1) })
	deposit(cur, t, sponsor, 5_000_000)
	if !strings.Contains(SeasonJSON(n+1), `"prize":6000001,`) {
		t.Fatal("deposits during a season never change its prize")
	}
	kim, lou, moe := testutils.TestAddress("prize-kim"), testutils.TestAddress("prize-lou"), testutils.TestAddress("prize-moe")
	for i := 0; i < PrizeMinWins; i++ {
		beatNauarch(cur, t, kim, 0)
		beatNauarch(cur, t, lou, 5)
	}
	beatNauarch(cur, t, moe, 0)
	uassert.AbortsWithMessage(t, cur, ErrPrizeOpen.Error(), func() { PaySeasonPrize(cross(cur), n+1) })
	uassert.AbortsWithMessage(t, cur, ErrNoPrize.Error(), func() { PaySeasonPrize(cross(cur), n-1) })
	nextSeason()
	if !strings.Contains(Render("season/"+strconv.Itoa(n+1)), "waits for anyone to call PaySeasonPrize") {
		t.Fatal("an unpaid prize of a closed season says so")
	}
	fund, held = PrizeFund(), realmCoins()
	testing.SetRealm(testing.NewUserRealm(moe))
	PaySeasonPrize(cross(cur), n+1)
	first, second := int64(6_000_001)*PrizeShares[0]/100, int64(6_000_001)*PrizeShares[1]/100
	if coinsOf(kim) != first || coinsOf(lou) != second || coinsOf(moe) != 0 {
		t.Fatalf("places pay their share and too few wins pay nothing: %d %d %d", coinsOf(kim), coinsOf(lou), coinsOf(moe))
	}
	if PrizeFund() != fund+6_000_001-first-second || realmCoins() != held-first-second {
		t.Fatalf("the empty place and the rounding dust return to the fund: fund %d coins %d", PrizeFund(), realmCoins())
	}
	if realmCoins()-held0 != PrizeFund()-fund0 {
		t.Fatalf("every coin that came in is in the fund or was paid out: coins %d fund %d", realmCoins()-held0, PrizeFund()-fund0)
	}
	uassert.AbortsWithMessage(t, cur, ErrPrizePaid.Error(), func() { PaySeasonPrize(cross(cur), n+1) })
	page := Render("season/" + strconv.Itoa(n+1))
	if !strings.Contains(SeasonJSON(n+1), `"prize_paid":true`) || !strings.Contains(page, "Settled;") || !strings.Contains(page, "| Prize place |") {
		t.Fatalf("the season shows the settled prize and its own standings: %s", page)
	}
}

func TestOnlyProvenWinsAgainstHisSideEarnPrizePoints(cur realm, t *testing.T) {
	n := nextSeason()
	a, b := fleet(0), fleet(10)
	nia, oto := testutils.TestAddress("prize-nia"), testutils.TestAddress("prize-oto")
	testing.SetRealm(testing.NewUserRealm(nia))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(oto))
	JoinBattle(cross(cur), id, b.root(), "")
	duel := load(id)
	exchange(t, duel, oto, nia, a, a.water()[0])
	for _, cell := range b.ships() {
		exchange(t, duel, nia, oto, b, cell)
	}
	testing.SetRealm(testing.NewUserRealm(nia))
	Reveal(cross(cur), id, a.cellsText(), a.saltsHex())
	if !duel.scored() || standingOf(seasonOf(n), nia).PrizeWins != 0 || standingOf(seasonOf(n), nia).PrizePoints != 0 {
		t.Fatal("a scored duel win earns no prize points")
	}
	pat := testutils.TestAddress("prize-pat")
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	p, s := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(pat))
	lost := ChallengeNauarch(cross(cur), p.root(), 0)
	testing.SetRealm(testing.NewUserRealm(navy))
	JoinBattle(cross(cur), lost, s.root(), "")
	lb := load(lost)
	exchange(t, lb, navy, pat, p, p.water()[0])
	for _, cell := range s.ships()[:19] {
		exchange(t, lb, pat, navy, s, cell)
	}
	exchange(t, lb, pat, navy, s, s.water()[0])
	testing.SetRealm(testing.NewUserRealm(pat))
	Resign(cross(cur), lost)
	testing.SetRealm(testing.NewUserRealm(navy))
	Reveal(cross(cur), lost, s.cellsText(), s.saltsHex())
	st := standingOf(seasonOf(n), pat)
	if !lb.scored() || st.XP == 0 || st.PrizePoints != 0 || st.PrizeWins != 0 {
		t.Fatalf("landing hits and then losing earns XP but no prize points: xp %d points %d", st.XP, st.PrizePoints)
	}
	before := st.PrizePoints
	beatNauarch(cur, t, pat, 0)
	want := (FleetCells*XPHit + XPWin) * int(Tiers[TopTier].Share)
	if st.PrizePoints != before+want || st.PrizeWins != 1 {
		t.Fatalf("a proven win at the top rung earns its XP times the rung: %d, want %d", st.PrizePoints, want)
	}
	for _, x := range seasonOf(n).ByPrize {
		if x.Addr == pat {
			t.Fatal("the prize board lists a captain only from the third win")
		}
	}
}

func TestIneligibleCaptainsCannotCrowdThePrizeBoard(t *testing.T) {
	s := &Season{N: 9999}
	for i := 0; i < SeasonBoard+5; i++ {
		st := standingOf(s, testutils.TestAddress("crowd-"+strconv.Itoa(i)))
		st.PrizePoints, st.PrizeWins = 5000, PrizeMinWins-1
		if st.PrizeWins >= PrizeMinWins {
			s.ByPrize = rankPrize(s.ByPrize, st)
		}
	}
	if len(s.ByPrize) != 0 {
		t.Fatal("captains short of the wins stay off the board")
	}
	first, second := standingOf(s, testutils.TestAddress("tie-a")), standingOf(s, testutils.TestAddress("tie-b"))
	first.PrizePoints, first.PrizeWins, first.PrizeAt = 300, PrizeMinWins, 20
	second.PrizePoints, second.PrizeWins, second.PrizeAt = 300, PrizeMinWins, 10
	s.ByPrize = rankPrize(rankPrize(s.ByPrize, first), second)
	if s.ByPrize[0] != second {
		t.Fatal("equal points go to the captain who reached them first")
	}
}

func TestBattlesAgainstHisSideAreCappedPerDay(cur realm, t *testing.T) {
	testing.SkipHeights(BlocksPerDay)
	max := testutils.TestAddress("cap-max")
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	testing.SetRealm(testing.NewUserRealm(max))
	id := ChallengeNauarch(cross(cur), fleet(0).root(), 0)
	Resign(cross(cur), id)
	if c, _ := captainOf(max); c.Fights != 0 {
		t.Fatalf("a challenge withdrawn before he joined gives the slot back: %d", c.Fights)
	}
	for i := 0; i < NauarchDailyLimit; i++ {
		id := ChallengeNauarch(cross(cur), fleet(i).root(), 0)
		testing.SetRealm(testing.NewUserRealm(navy))
		JoinBattle(cross(cur), id, fleet(10).root(), "")
		testing.SetRealm(testing.NewUserRealm(max))
		Resign(cross(cur), id)
	}
	uassert.AbortsWithMessage(t, cur, ErrDailyLimit.Error(), func() { ChallengeNauarch(cross(cur), fleet(99).root(), 0) })
	testing.SkipHeights(BlocksPerDay)
	ChallengeNauarch(cross(cur), fleet(98).root(), 0)
}

func TestPrizeAmountsReadAsGnot(t *testing.T) {
	for in, want := range map[int64]string{0: "0 GNOT", 3_000_000: "3 GNOT", 1_500_000: "1.5 GNOT", 250: "0.00025 GNOT"} {
		if got := gnot(in); got != want {
			t.Fatalf("%d ugnot reads %q, want %q", in, got, want)
		}
	}
	if !strings.Contains(prizeLine(seasonNow()+50), "No GNOT prize is announced") {
		t.Fatal("a season without a prize says so")
	}
}
