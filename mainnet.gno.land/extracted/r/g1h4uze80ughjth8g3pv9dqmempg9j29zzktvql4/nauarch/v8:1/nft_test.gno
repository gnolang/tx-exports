package nauarch

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func beatNauarch(cur realm, t *testing.T, captain address, hitsTaken int) int {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	SetNauarch(cross(cur), navy)
	p, n := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(captain))
	enlist(captain, now()).Ladder = TopTier
	id := ChallengeNauarch(cross(cur), p.root(), TopTier)
	testing.SetRealm(testing.NewUserRealm(navy))
	JoinBattle(cross(cur), id, n.root(), "")
	b := load(id)
	for _, cell := range p.ships()[:hitsTaken] {
		exchange(t, b, navy, captain, p, cell)
	}
	exchange(t, b, navy, captain, p, p.water()[0])
	for _, cell := range n.ships() {
		exchange(t, b, captain, navy, n, cell)
	}
	testing.SetRealm(testing.NewUserRealm(captain))
	Reveal(cross(cur), id, p.cellsText(), p.saltsHex())
	if b.Status != Finished || b.Winner != 0 {
		t.Fatal("the captain sank the Nauarch")
	}
	return id
}

func TestSkinsAreClaimedOncePerCaptain(cur realm, t *testing.T) {
	erin := testutils.TestAddress("relic-erin")
	testing.SetRealm(testing.NewUserRealm(erin))
	tid := ClaimSkin(cross(cur), "coral")
	if tid != "skin/coral/1" || !owns(erin, tid) {
		t.Fatalf("erin holds the first coral: %s", tid)
	}
	uassert.AbortsWithMessage(t, cur, ErrSkinOwned.Error(), func() { ClaimSkin(cross(cur), "coral") })
	uassert.AbortsWithMessage(t, cur, ErrNoSkin.Error(), func() { ClaimSkin(cross(cur), "rainbow") })
	uassert.AbortsWithMessage(t, cur, ErrSkinRank.Error(), func() { ClaimSkin(cross(cur), "admiral") })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1)})
	uassert.AbortsWithMessage(t, cur, ErrSkinFree.Error(), func() { ClaimSkin(cross(cur), "ghost") })
	testing.SetOriginSend(nil)
	EquipSkin(cross(cur), tid)
	if !strings.Contains(PlayerJSON(erin), `"skin":"coral"`) {
		t.Fatalf("the equipped skin is public: %s", PlayerJSON(erin))
	}
	uassert.AbortsWithMessage(t, cur, ErrNotYours.Error(), func() { EquipSkin(cross(cur), "skin/coral/2") })
}

func TestBoughtSkinPaysTheHarbour(cur realm, t *testing.T) {
	frank := testutils.TestAddress("relic-frank")
	purse := testutils.TestAddress("purse")
	testing.SetRealm(testing.NewUserRealm(frank))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	uassert.AbortsWithMessage(t, cur, ErrNoHarbour.Error(), func() { ClaimSkin(cross(cur), "kraken") })
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(admin.Owner()))
	uassert.AbortsWithMessage(t, cur, ErrInvalidHarbour.Error(), func() { SetHarbour(cross(cur), address("")) })
	SetHarbour(cross(cur), purse)
	testing.SetRealm(testing.NewUserRealm(frank))
	uassert.AbortsWithMessage(t, cur, ErrSkinPrice.Error(), func() { ClaimSkin(cross(cur), "kraken") })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 999_999)})
	uassert.AbortsWithMessage(t, cur, ErrSkinPrice.Error(), func() { ClaimSkin(cross(cur), "kraken") })
	testing.IssueCoins(chain.PackageAddress("gno.land"+home), chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	fundBefore := PrizeFund()
	tid := ClaimSkin(cross(cur), "kraken")
	testing.SetOriginSend(nil)
	if !owns(frank, tid) {
		t.Fatal("frank holds the kraken")
	}
	bank := banker.NewReadonlyBanker()
	if got := bank.GetCoins(purse).AmountOf("ugnot"); got != 1_000_000*(100-SkinFundPct)/100 {
		t.Fatalf("part of the price goes to the harbour purse: %d", got)
	}
	if PrizeFund() != fundBefore+1_000_000*SkinFundPct/100 {
		t.Fatalf("the rest grows the prize fund: %d", PrizeFund())
	}
	gina := testutils.TestAddress("relic-gina")
	uassert.AbortsWithMessage(t, cur, ErrNoCaptain.Error(), func() { GiveRelic(cross(cur), gina, tid) })
	testing.SetRealm(testing.NewUserRealm(gina))
	ClaimSkin(cross(cur), "brine")
	testing.SetRealm(testing.NewUserRealm(frank))
	GiveRelic(cross(cur), gina, tid)
	if !owns(gina, tid) || owns(frank, tid) || !strings.Contains(RelicsJSON(gina), tid) || strings.Contains(RelicsJSON(frank), tid) {
		t.Fatal("a skin can change hands and the cabins follow")
	}
	uassert.AbortsWithMessage(t, cur, ErrNotYours.Error(), func() { GiveRelic(cross(cur), gina, tid) })
}

func TestMedalsAreEarnedInBattleAndBound(cur realm, t *testing.T) {
	hal := testutils.TestAddress("relic-hal")
	testing.SetRealm(testing.NewUserRealm(hal))
	uassert.AbortsWithMessage(t, cur, ErrNoCaptain.Error(), func() { ClaimFlagship(cross(cur)) })
	id := beatNauarch(cur, t, hal, 2)
	relics := RelicsJSON(hal)
	for _, kind := range []string{MedalBountyHunter, MedalCleanWater, MedalSniper} {
		if !strings.Contains(relics, `"kind":"`+kind+`"`) {
			t.Fatalf("hal earned %s: %s", kind, relics)
		}
	}
	if strings.Contains(relics, MedalDouser) || strings.Contains(relics, `"kind":"`+MedalStreak) {
		t.Fatalf("one win is not three: %s", relics)
	}
	testing.SetRealm(testing.NewUserRealm(hal))
	tid := ClaimMedal(cross(cur), MedalSniper)
	uassert.AbortsWithMessage(t, cur, ErrMedalMinted.Error(), func() { ClaimMedal(cross(cur), MedalSniper) })
	uassert.AbortsWithMessage(t, cur, ErrNoMedal.Error(), func() { ClaimMedal(cross(cur), MedalStreak) })
	uassert.AbortsWithMessage(t, cur, ErrBound.Error(), func() { GiveRelic(cross(cur), bob, tid) })
	ship := ClaimFlagship(cross(cur))
	uassert.AbortsWithMessage(t, cur, ErrFlagship.Error(), func() { ClaimFlagship(cross(cur)) })
	uassert.AbortsWithMessage(t, cur, ErrNotSkin.Error(), func() { EquipSkin(cross(cur), ship) })
	uassert.AbortsWithMessage(t, cur, ErrBound.Error(), func() { GiveRelic(cross(cur), bob, ship) })
	if !strings.Contains(Render("relic/"+tid), "battle "+strconv.Itoa(id)) || !strings.Contains(Render("relic/"+ship), "Flagship of") {
		t.Fatal("relics render with their story")
	}
	if !strings.Contains(Render("relics"), "Lighthouse douser") || !strings.Contains(CatalogJSON(), `"name":"abyss"`) {
		t.Fatal("the catalog is public")
	}
	beatNauarch(cur, t, hal, 9)
	beatNauarch(cur, t, hal, 9)
	relics = RelicsJSON(hal)
	if !strings.Contains(relics, MedalDouser) || !strings.Contains(relics, MedalStreak) || !strings.Contains(relics, `"streak":3`) {
		t.Fatalf("three wins over the Nauarch in a row: %s", relics)
	}
	if Render("relic/skin/none/9") != notFound() {
		t.Fatal("unknown relics are not found")
	}
}

func TestTheCoveMedalGoesOncePerCaptain(cur realm, t *testing.T) {
	ivy := testutils.TestAddress("cove-ivy")
	testing.SetRealm(testing.NewUserRealm(ivy))
	before := CoveFinders()
	tid := FindCove(cross(cur))
	if tid != medalID(ivy, MedalSmuggler) || !owns(ivy, tid) || CoveFinders() != before+1 {
		t.Fatalf("ivy holds the smuggler medal: %s", tid)
	}
	uassert.AbortsWithMessage(t, cur, ErrMedalMinted.Error(), func() { FindCove(cross(cur)) })
	if page := Render("relic/" + tid); strings.Contains(page, "battle/0") || !strings.Contains(page, "Smuggler") {
		t.Fatalf("the cove medal names no battle: %s", page)
	}
}
