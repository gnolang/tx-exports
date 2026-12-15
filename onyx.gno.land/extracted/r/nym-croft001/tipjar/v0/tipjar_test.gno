package tipjar

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v0"
)

func resetJars() {
	jars = avl.Tree{}
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

// TestTipForwardsAndHoldsNothing covers Blueprint §8.1 T9 (strictly non-custodial).
func TestTipForwardsAndHoldsNothing(cur realm, t *testing.T) {
	resetJars()
	owner := testutils.TestAddress("tj-owner")
	tipper := testutils.TestAddress("tj-tipper")
	realmAddr := chain.PackageAddress(realmPath)

	ro := banker.NewReadonlyBanker()
	ownerBefore := ro.GetCoin(owner, "ugnot")

	// Fund the realm's origin-send envelope (in gno test, OriginSend credits the realm).
	tipAmt := int64(1_000_000) // 1 GNOT
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", tipAmt)})
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", tipAmt)})

	Tip(cross(cur), owner, "Great work on Croft!")

	// Assert owner received 100% of the tip.
	ownerAfter := ro.GetCoin(owner, "ugnot")
	if ownerAfter-ownerBefore != tipAmt {
		t.Fatalf("owner balance delta = %d, want %d", ownerAfter-ownerBefore, tipAmt)
	}

	// Assert tipjar realm holds ZERO balance afterwards (T9).
	if realmBal := ro.GetCoin(realmAddr, "ugnot"); realmBal != 0 {
		t.Fatalf("tipjar realm retained balance %dugnot, want 0", realmBal)
	}

	if TotalReceived(owner) != tipAmt {
		t.Fatalf("TotalReceived = %d, want %d", TotalReceived(owner), tipAmt)
	}

	out := Widget().Render(croftkit.RenderCtx{Owner: owner, Cfg: "amounts=1,5"})
	for _, want := range []string{
		"⚡ Tip 1 GNOT",
		"⚡ Tip 5 GNOT",
		".send=1000000ugnot",
		"**Total received:** 1 GNOT",
		"Great work on Croft",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("tipjar render missing %q:\n%s", want, out)
		}
	}
}

func TestTipValidationAndSecurity(cur realm, t *testing.T) {
	resetJars()
	owner := testutils.TestAddress("tj-sec-owner")
	tipper := testutils.TestAddress("tj-sec-tipper")
	realmAddr := chain.PackageAddress(realmPath)

	// Self-tip rejected
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	assertAborts(t, "self tip", func() {
		Tip(cross(cur), owner, "hi")
	})

	// Below minimum (< 0.1 GNOT) rejected
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 99_999)})
	assertAborts(t, "below min tip", func() {
		Tip(cross(cur), owner, "tiny")
	})

	// Non-ugnot denom rejected
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("uatom", 1_000_000)})
	assertAborts(t, "non-ugnot denom", func() {
		Tip(cross(cur), owner, "wrong coin")
	})

	// Realm caller rejected (T2)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/v0"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	assertAborts(t, "realm caller", func() {
		Tip(cross(cur), owner, "bot")
	})

	// Forged button in note is escaped (T3)
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 500_000)})
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 500_000)})
	Tip(cross(cur), owner, `<gno-button href="/r/evil$help" label="Pwn" />`)

	out := Widget().Render(croftkit.RenderCtx{Owner: owner})
	if strings.Contains(out, `<gno-button href="/r/evil`) || strings.Contains(out, "/r/evil$help") {
		t.Fatalf("forged button in tip note survived:\n%s", out)
	}
}

func TestTipjarConfigValidation(t *testing.T) {
	w := Widget()
	for _, good := range []string{"", "amounts=1,5", "amounts=0.1,2.5,10000"} {
		if err := w.ValidateCfg(good); err != nil {
			t.Errorf("expected valid cfg %q, got %v", good, err)
		}
	}
	for _, bad := range []string{"amounts=0.05", "amounts=10001", "amounts=1,2,3,4", "max=10", "amounts="} {
		if err := w.ValidateCfg(bad); err == nil {
			t.Errorf("expected invalid cfg %q to fail", bad)
		}
	}
}

func TestTipjarPageScopedIsolationAndZeroCustody(cur realm, t *testing.T) {
	resetJars()
	owner := testutils.TestAddress("tip-scope-owner")
	tipper := testutils.TestAddress("tip-scope-tipper")
	realmAddr := chain.PackageAddress(realmPath)
	ro := banker.NewReadonlyBanker()

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	TipPage(cross(cur), owner, "alice/grant", "For docs")

	if TotalReceivedPage(owner, "alice/grant") != 1_000_000 {
		t.Fatalf("expected 1_000_000 on grant page, got %d", TotalReceivedPage(owner, "alice/grant"))
	}
	if TotalReceivedPage(owner, "alice/other") != 0 || TotalReceived(owner) != 0 {
		t.Fatalf("tip leaked across page scopes")
	}
	if bal := ro.GetCoin(realmAddr, "ugnot"); bal != 0 {
		t.Fatalf("tipjar retained %d ugnot on TipPage", bal)
	}

	out := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "alice/grant"})
	if !strings.Contains(out, "TipPage") || !strings.Contains(out, "For docs") {
		t.Fatalf("expected TipPage link and note in render:\n%s", out)
	}
}

// TestTipjarFundingGoalModeT16 covers E3 security threat T16:
// goal progress bar renders accurately, malformed goal/label rejected,
// forged tags in label neutralized, and realm holds 0 balance.
func TestTipjarFundingGoalModeT16(cur realm, t *testing.T) {
	resetJars()
	w := Widget()

	// Valid goal configs.
	for _, good := range []string{
		"amounts=1,5,25 ; goal=100 ; label=Fund Gno Docs",
		"goal=10",
		"goal=50 ; amounts=5,10",
	} {
		if err := w.ValidateCfg(good); err != nil {
			t.Errorf("expected valid goal cfg %q, got %v", good, err)
		}
	}
	// Invalid goal/label configs.
	for _, bad := range []string{
		"goal=0",
		"goal=-5",
		"goal=999999",
		"goal=abc",
		"label=",
	} {
		if err := w.ValidateCfg(bad); err == nil {
			t.Errorf("expected invalid goal cfg %q to fail", bad)
		}
	}

	owner := testutils.TestAddress("goal-owner")
	backer := testutils.TestAddress("goal-backer")
	realmAddr := chain.PackageAddress(realmPath)
	ro := banker.NewReadonlyBanker()

	// Backer contributes 5 GNOT toward a 10 GNOT goal (50%).
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	TipPage(cross(cur), owner, "alice/campaign", "Let's ship it")

	if bal := ro.GetCoin(realmAddr, "ugnot"); bal != 0 {
		t.Fatalf("T16: tipjar retained %d ugnot in goal mode", bal)
	}

	out := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "alice/campaign",
		Cfg:    `amounts=1,5 ; goal=10 ; label=Docs <gno-button href="/r/x$help" />`,
	})
	if strings.Contains(out, "Fuel the Change") {
		t.Errorf("tipjar render must not include default Fuel the Change headline:\n%s", out)
	}
	for _, want := range []string{"🎯", "5 / 10 GNOT", "50% funded", "⚡ Fund 1 GNOT", "Top tippers", "Recent tips"} {
		if !strings.Contains(out, want) {
			t.Errorf("goal render missing %q:\n%s", want, out)
		}
	}
	if strings.Contains(out, "/r/x$help") {
		t.Fatalf("T16: forged $help in goal label survived:\n%s", out)
	}

	// Hard cap rejects overfunding on-chain and hides fund buttons once reached.
	testing.SetRealm(testing.NewUserRealm(owner))
	SetGoalCap(cross(cur), "alice/campaign", 10_000_000)

	// Trying to send 6 GNOT when only 5 GNOT remain must abort.
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 6_000_000)})
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 6_000_000)})
	assertAborts(t, "overfunding rejected", func() {
		TipPage(cross(cur), owner, "alice/campaign", "Too much")
	})

	// Sending the exact remaining 5 GNOT succeeds and closes funding UI.
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	TipPage(cross(cur), owner, "alice/campaign", "Final 5 GNOT")
	doneOut := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "alice/campaign",
		Cfg:    "amounts=1,5 ; goal=10 ; label=Docs",
	})
	if !strings.Contains(doneOut, "Campaign Funded!") || strings.Contains(doneOut, "⚡ Fund") {
		t.Fatalf("funded campaign should show funded banner and hide buttons:\n%s", doneOut)
	}
}


func TestTipjarEscrowAutoPayoutAndCreatorContribution(cur realm, t *testing.T) {
	owner := testutils.TestAddress("escrow_owner")
	donor := testutils.TestAddress("escrow_donor")
	wallet := testutils.TestAddress("escrow_payout_wallet")

	// Default heading when label= is omitted must be "Funding Goal", never "Small Acts".
	rendered := Widget().Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "escrow-demo",
		Cfg:    "amounts=1,5 ; goal=10 ; beneficiary=" + wallet.String(),
	})
	if strings.Contains(rendered, "Small Acts") {
		t.Fatalf("unexpected hardcoded Small Acts title in default goal render:\n%s", rendered)
	}
	if !strings.Contains(rendered, "## 🎯 Funding Goal") {
		t.Fatalf("expected default Funding Goal heading, got:\n%s", rendered)
	}

	// Sync cap & beneficiary via host realm
	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncGoalCapFromHost(cross(cur), owner, "escrow-demo", "amounts=1,5 ; goal=10 ; beneficiary="+wallet.String())

	if BeneficiaryPage(owner, "escrow-demo") != wallet {
		t.Fatalf("expected beneficiary %s, got %s", wallet, BeneficiaryPage(owner, "escrow-demo"))
	}

	realmAddr := chain.PackageAddress(realmPath)
	b := banker.NewReadonlyBanker()
	walletBefore := b.GetCoins(wallet).AmountOf("ugnot")

	// 1) Creator contributes 4 GNOT to their own goal campaign -> held in escrow!
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 4_000_000)})
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 4_000_000)})
	TipPage(cross(cur), owner, "escrow-demo", "creator kickoff")

	if EscrowBalancePage(owner, "escrow-demo") != 4_000_000 {
		t.Fatalf("expected 4 GNOT in escrow, got %d", EscrowBalancePage(owner, "escrow-demo"))
	}
	if IsPaidOutPage(owner, "escrow-demo") {
		t.Fatalf("campaign should not be paid out before reaching target")
	}
	if b.GetCoins(wallet).AmountOf("ugnot") != walletBefore {
		t.Fatalf("payout wallet should not receive funds until goal is met")
	}

	// 2) Donor contributes remaining 6 GNOT -> hits 10 GNOT target and auto-pays out to chosen wallet!
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 6_000_000)})
	testing.SetOriginCaller(donor)
	testing.SetRealm(testing.NewUserRealm(donor))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 6_000_000)})
	TipPage(cross(cur), owner, "escrow-demo", "hitting target")

	if EscrowBalancePage(owner, "escrow-demo") != 0 {
		t.Fatalf("expected 0 escrow after payout, got %d", EscrowBalancePage(owner, "escrow-demo"))
	}
	if !IsPaidOutPage(owner, "escrow-demo") {
		t.Fatalf("expected IsPaidOutPage to be true after meeting goal")
	}
	walletAfter := b.GetCoins(wallet).AmountOf("ugnot")
	if walletAfter-walletBefore != 10_000_000 {
		t.Fatalf("expected payout wallet to receive 10 GNOT, got %d", walletAfter-walletBefore)
	}
}

func TestEscrowRefundAndFreezeGuards(cur realm, t *testing.T) {
	owner := testutils.TestAddress("escrow-owner-sec")
	pubBacker := testutils.TestAddress("escrow-pub-sec")
	privBacker := testutils.TestAddress("escrow-priv-sec")
	attacker := testutils.TestAddress("escrow-attacker-sec")

	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncGoalCapFromHost(cross(cur), owner, "refund-demo", "amounts=1,5 ; goal=10")

	realmAddr := chain.PackageAddress(realmPath)
	b := banker.NewReadonlyBanker()

	// Public backer sends 3 GNOT -> escrowed
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 3_000_000)})
	testing.SetOriginCaller(pubBacker)
	testing.SetRealm(testing.NewUserRealm(pubBacker))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 3_000_000)})
	TipPage(cross(cur), owner, "refund-demo", "public backer")

	// Private backer sends 2 GNOT -> escrowed
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	testing.SetOriginCaller(privBacker)
	testing.SetRealm(testing.NewUserRealm(privBacker))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	TipPrivate(cross(cur), owner, "refund-demo", "private backer")

	if EscrowBalancePage(owner, "refund-demo") != 5_000_000 {
		t.Fatalf("expected 5 GNOT in escrow, got %d", EscrowBalancePage(owner, "refund-demo"))
	}

	// SyncGoalCapFromHost must freeze beneficiary & goal once escrow > 0
	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncGoalCapFromHost(cross(cur), owner, "refund-demo", "amounts=1,5 ; goal=5 ; beneficiary="+attacker.String())
	if BeneficiaryPage(owner, "refund-demo") != owner {
		t.Fatalf("expected beneficiary to stay frozen as owner, got %s", BeneficiaryPage(owner, "refund-demo"))
	}

	// SetGoalCap(..., 0) must panic while escrow > 0
	testing.SetRealm(testing.NewUserRealm(owner))
	if r := revive(func() { SetGoalCap(cross(cur), "refund-demo", 0) }); r == nil {
		t.Fatalf("expected SetGoalCap(0) to panic while escrow > 0")
	}

	// Owner closes campaign before target met -> backers can ClaimRefund
	SetClosed(cross(cur), "refund-demo", true)

	pubBefore := b.GetCoins(pubBacker).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(pubBacker))
	ClaimRefund(cross(cur), owner, "refund-demo")
	if b.GetCoins(pubBacker).AmountOf("ugnot")-pubBefore != 3_000_000 {
		t.Fatalf("expected public backer to receive 3 GNOT refund")
	}

	privBefore := b.GetCoins(privBacker).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(privBacker))
	ClaimRefund(cross(cur), owner, "refund-demo")
	if b.GetCoins(privBacker).AmountOf("ugnot")-privBefore != 2_000_000 {
		t.Fatalf("expected private backer to receive 2 GNOT refund")
	}

	if EscrowBalancePage(owner, "refund-demo") != 0 {
		t.Fatalf("expected 0 escrow after all refunds, got %d", EscrowBalancePage(owner, "refund-demo"))
	}

	// Double-claim must panic
	if r := revive(func() { ClaimRefund(cross(cur), owner, "refund-demo") }); r == nil {
		t.Fatalf("expected duplicate ClaimRefund to panic")
	}
}
