package tipjar

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

func TestTipjarV2_R05_R13_RenderTrustsOnChainStateOverMutatedCfg(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r05-owner")
	backer := testutils.TestAddress("v2-r05-backer")
	attacker := testutils.TestAddress("v2-r05-attacker")
	realmAddr := chain.PackageAddress(realmPath)
	w := Widget()

	testing.SetRealm(testing.NewUserRealm(owner))
	SetGoalCap(cross(cur), "r05camp", 10_000_000)

	// Backer contributes 4 GNOT into escrow.
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 4_000_000)})
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 4_000_000)})
	TipPage(cross(cur), owner, "r05camp", "backing")

	// Owner closes campaign before reaching 10 GNOT -> refunds available.
	testing.SetRealm(testing.NewUserRealm(owner))
	SetClosed(cross(cur), "r05camp", true)

	// Attack 1: Lower goal=2 in slot.Cfg below raised (4 GNOT) and inject attacker beneficiary.
	outLowered := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "r05camp",
		Cfg:    "amounts=1,5 ; goal=2 ; beneficiary=" + attacker.String(),
	})
	if strings.Contains(outLowered, "Campaign Funded!") {
		t.Fatalf("R-05: lowered slot.Cfg goal must NOT spoof Campaign Funded!:\n%s", outLowered)
	}
	if !strings.Contains(outLowered, "Claim Escrow Refund") {
		t.Fatalf("R-05: refund CTA must remain visible despite lowered slot.Cfg goal:\n%s", outLowered)
	}
	if !strings.Contains(outLowered, `variant="warning" />`) {
		t.Fatalf("R-13: refund button must use standard self-closing <gno-button ... /> syntax:\n%s", outLowered)
	}
	if strings.Contains(outLowered, shortAddr(attacker.String())) {
		t.Fatalf("R-05: mutated slot.Cfg beneficiary must not spoof payout wallet while funds escrowed:\n%s", outLowered)
	}

	// Attack 2: Remove goal= entirely from slot.Cfg to try switching to plain tipjar UI.
	outStripped := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "r05camp",
		Cfg:    "amounts=1,5",
	})
	if !strings.Contains(outStripped, "Claim Escrow Refund") {
		t.Fatalf("R-05: removing goal= from slot.Cfg must not hide escrow refund CTA:\n%s", outStripped)
	}
}

func TestTipjarV2_R08_R09_R14_DeadlineCapAndIsGoalReached(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r08-owner")
	tipper := testutils.TestAddress("v2-r08-tipper")
	realmAddr := chain.PackageAddress(realmPath)
	w := Widget()

	// R-09: Plain tip of 5 GNOT first.
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	testing.SetRealm(testing.NewUserRealm(tipper))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	TipPage(cross(cur), owner, "r09jar", "plain tip")

	testing.SetRealm(testing.NewUserRealm(owner))
	assertAborts(t, "R-09: SetGoalCap <= totalUgnot must panic", func() {
		SetGoalCap(cross(cur), "r09jar", 5_000_000)
	})
	assertAborts(t, "R-09: SetGoalCap < totalUgnot must panic", func() {
		SetGoalCap(cross(cur), "r09jar", 3_000_000)
	})
	// Higher cap succeeds and sets deadline; Render displays deadline.
	SetGoalCap(cross(cur), "r09jar", 10_000_000)
	out := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "r09jar",
		Cfg:    "amounts=1,5 ; goal=10",
	})
	if !strings.Contains(out, "Refund deadline: block #") {
		t.Fatalf("R-08: active campaign render must display refund deadline:\n%s", out)
	}

	// R-08: Clearing cap resets deadline to 0.
	SetGoalCap(cross(cur), "r09jar", 0)
	j := getJar(owner, "r09jar")
	if j.deadlineHeight != 0 {
		t.Fatalf("R-08: clearing capUgnot must reset deadlineHeight to 0, got %d", j.deadlineHeight)
	}

	// R-09 (v3): Plain tips >= cfg goal (when capUgnot == 0 and !paidOut) must NOT claim "Escrowed funds automatically paid out".
	plainGoalOut := w.Render(croftkit.RenderCtx{
		Owner:  owner,
		PageID: "r09jar",
		Cfg:    "amounts=1,5 ; goal=5",
	})
	if strings.Contains(plainGoalOut, "Escrowed funds automatically paid out") {
		t.Fatalf("R-09: non-paid-out jar must not claim escrowed funds were paid out:\n%s", plainGoalOut)
	}

	// R-14: Closed unfunded campaign must NOT report IsGoalReached == true.
	SetGoalCap(cross(cur), "r14jar", 10_000_000)
	SetClosed(cross(cur), "r14jar", true)
	if IsGoalReached(owner, "r14jar", "goal=10") {
		t.Fatalf("R-14: closed unfunded campaign must not return IsGoalReached == true")
	}
}
