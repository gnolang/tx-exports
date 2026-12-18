package croft

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
)

type panicValidateWidget struct{}

func (panicValidateWidget) Kind() string     { return "test.panicval" }
func (panicValidateWidget) Describe() string { return "Panics in ValidateCfg" }
func (panicValidateWidget) ValidateCfg(string) error {
	panic("hostile ValidateCfg panic")
}
func (panicValidateWidget) Render(croftkit.RenderCtx) string { return "ok" }

func TestAuditV2_R01_TransferStripsBeneficiaryAndClearsPendingOnMutation(cur realm, t *testing.T) {
	seller := testutils.TestAddress("v2-r01-seller")
	buyer := testutils.TestAddress("v2-r01-buyer")

	testing.SetRealm(testing.NewUserRealm(seller))
	PublishCroftfile(cross(cur), "v2r01page", "title: R01 Campaign\ntype: campaign\nwidget: tipjar | amounts=1,5 ; goal=10 ; beneficiary="+seller.String()+"\n")

	// Offer transfer to buyer, then seller mutates the page to attempt front-running.
	OfferTransfer(cross(cur), "v2r01page", buyer)
	EditSlotFor(cross(cur), "v2r01page", 0, "amounts=1,5 ; goal=20 ; beneficiary="+seller.String())

	// PendingOwner must have been cleared by the mutation.
	testing.SetRealm(testing.NewUserRealm(buyer))
	v2AssertAborts(t, "R-01: AcceptTransfer must fail after seller mutates page", func() {
		AcceptTransfer(cross(cur), "v2r01page")
	})

	// Seller re-offers without mutating; buyer accepts.
	testing.SetRealm(testing.NewUserRealm(seller))
	OfferTransfer(cross(cur), "v2r01page", buyer)

	testing.SetRealm(testing.NewUserRealm(buyer))
	AcceptTransfer(cross(cur), "v2r01page")

	// Slot config must have beneficiary= stripped!
	p := getPage("v2r01page")
	if p == nil || len(p.Slots) == 0 {
		t.Fatalf("R-01: page missing after transfer")
	}
	if strings.Contains(strings.ToLower(p.Slots[0].Cfg), "beneficiary=") {
		t.Fatalf("R-01: beneficiary= survived AcceptTransfer in slot cfg: %q", p.Slots[0].Cfg)
	}
}

func TestAuditV2_R02_CreatePageRequiresRootOwnership(cur realm, t *testing.T) {
	alice := testutils.TestAddress("v2-r02-alice")
	bob := testutils.TestAddress("v2-r02-bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	PublishCroftfile(cross(cur), "v2r02alice", "title: Alice\ntype: project\n")
	sub := CreatePage(cross(cur), "event1")
	if sub != "v2r02alice/event1" {
		t.Fatalf("expected v2r02alice/event1, got %q", sub)
	}

	// Alice transfers only the sub-page to Bob.
	OfferTransfer(cross(cur), sub, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptTransfer(cross(cur), sub)

	// Bob must NOT be able to mint new pages under Alice's root handle.
	v2AssertAborts(t, "R-02: transferred sub-page owner cannot mint under another user's root", func() {
		CreatePage(cross(cur), "hijacked")
	})
}

func TestAuditV2_R03_TransferBlockedAfterPaidOut(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r03-owner")
	backer := testutils.TestAddress("v2-r03-backer")
	buyer := testutils.TestAddress("v2-r03-buyer")

	testing.SetRealm(testing.NewUserRealm(owner))
	PublishCroftfile(cross(cur), "v2r03paid", "title: R03 Paid\ntype: campaign\nwidget: tipjar | amounts=1,2 ; goal=2\n")

	// Fund the 2 GNOT goal completely so it pays out.
	tipjarAddr := chain.PackageAddress("gno.land/r/nym-croft001/tipjar/v1")
	testing.IssueCoins(tipjarAddr, chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	testing.SetRealm(testing.NewUserRealm(backer))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	tipjar.TipPage(cross(cur), owner, "v2r03paid", "full fund")

	if !tipjar.IsPaidOutPage(owner, "v2r03paid") {
		t.Fatalf("R-03 setup: expected campaign to be paid out")
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	v2AssertAborts(t, "R-03: OfferTransfer must block after campaign payout", func() {
		OfferTransfer(cross(cur), "v2r03paid", buyer)
	})
}

func TestAuditV2_R04_CustomWidgetCapCounter(cur realm, t *testing.T) {
	creator := testutils.TestAddress("v2-r04-creator")
	testing.SetRealm(testing.NewUserRealm(creator))

	for i := 0; i < MaxCustomWidgetsPerOwner; i++ {
		slug := "wcap" + strconv.Itoa(i)
		PublishCustomWidget(cross(cur), slug, "Widget "+strconv.Itoa(i), "Desc", "card", "hello")
	}
	// Updating an existing widget must still succeed (does not increment counter).
	PublishCustomWidget(cross(cur), "wcap0", "Widget 0 Updated", "Desc", "card", "hello v2")

	// Creating a 26th must abort.
	v2AssertAborts(t, "R-04: 26th custom widget must panic", func() {
		PublishCustomWidget(cross(cur), "wcap-overflow", "Overflow", "Desc", "card", "boom")
	})
}

func TestAuditV2_M01_PanickingValidateCfgAbortsTx(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/panicval/v1"))
	RegisterKind(cross(cur), panicValidateWidget{})
	owner := testutils.TestAddress("v2-m01-owner")
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	v2AssertAborts(t, "M-01: panicking ValidateCfg must abort write tx cleanly", func() {
		PublishCroftfile(cross(cur), "v2m01page", "title: Panic Val\ntype: project\nwidget: test.panicval | anything\n")
	})
}

func v2AssertAborts(t *testing.T, label string, fn func()) {
	if revive(fn) == nil {
		t.Fatalf("expected abort: %s", label)
	}
}

func TestAuditV2_M04_RemoveSlotClearsTipjarCap(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-m04-owner")
	testing.SetRealm(testing.NewUserRealm(owner))
	PublishCroftfile(cross(cur), "v2m04page", "title: M04 Page\ntype: campaign\nwidget: tipjar | amounts=1,5 ; goal=10\n")

	before := tipjar.Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "v2m04page", Cfg: "amounts=1,5"})
	if !strings.Contains(before, "0 / 10 GNOT") {
		t.Fatalf("M-04 setup: expected on-chain cap 10 GNOT before removal, got:\n%s", before)
	}
	RemoveSlotFor(cross(cur), "v2m04page", 0)
	after := tipjar.Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "v2m04page", Cfg: "amounts=1,5"})
	if strings.Contains(after, "0 / 10 GNOT") || strings.Contains(after, "Funding Goal") {
		t.Fatalf("M-04: expected cap to be cleared after removing tipjar slot, got:\n%s", after)
	}

	// M-04 (v3): Republishing a Croftfile without the tipjar slot must also clear capUgnot via applySpecToPage -> syncPageHostHooks.
	PublishCroftfile(cross(cur), "v2m04repub", "title: M04 Repub\ntype: campaign\nwidget: tipjar | amounts=1,5 ; goal=12\n")
	beforeRepub := tipjar.Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "v2m04repub", Cfg: "amounts=1,5"})
	if !strings.Contains(beforeRepub, "0 / 12 GNOT") {
		t.Fatalf("M-04 repub setup: expected 12 GNOT cap, got:\n%s", beforeRepub)
	}
	PublishCroftfile(cross(cur), "v2m04repub", "title: M04 Repub\ntype: project\nwidget: bio | No tipjar anymore\n")
	afterRepub := tipjar.Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "v2m04repub", Cfg: "amounts=1,5"})
	if strings.Contains(afterRepub, "0 / 12 GNOT") || strings.Contains(afterRepub, "Funding Goal") {
		t.Fatalf("M-04: republishing Croftfile without tipjar slot must clear cap, got:\n%s", afterRepub)
	}
}

func TestAuditV2_R10_R11_M08_Hardening(cur realm, t *testing.T) {
	// R-10: isLocalDevURL rejects @ userinfo bypass
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	v2AssertAborts(t, "R-10: SetStudioURL must reject @ userinfo bypass", func() {
		SetStudioURL(cross(cur), "http://localhost:80@evil.com")
	})

	// R-11: claimDisplayName rejects leading @ and another user's g1 address
	u1 := testutils.TestAddress("v2-r11-u1")
	u2 := testutils.TestAddress("v2-r11-u2")
	testing.SetRealm(testing.NewUserRealm(u1))
	v2AssertAborts(t, "R-11: SetUsername must reject leading @", func() {
		SetUsername(cross(cur), "@spoof")
	})
	v2AssertAborts(t, "R-11: SetUsername must reject another user's g1 address", func() {
		SetUsername(cross(cur), u2.String())
	})

	// M-08: builder & directory 404 paths sanitize backticks safely
	editOut := Render("edit:bad`link`[x](/r/a$help)")
	if !strings.Contains(editOut, "``bad`link`") {
		t.Fatalf("M-08: builder 404 did not use multi-backtick code span: %s", editOut)
	}
	dirOut := Render("dir/bad`link`[x](/r/a$help)")
	if !strings.Contains(dirOut, "``bad`link`") {
		t.Fatalf("M-08: directory 404 did not use multi-backtick code span: %s", dirOut)
	}
	// Avoid unused import warning for runtime if needed
	_ = runtime.ChainHeight()
}
