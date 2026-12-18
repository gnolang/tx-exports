package croft

import (
	"chain"
	"strings"
	"testing"
	"unicode/utf8"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/feed/v1"
	"gno.land/r/nym-croft001/poll/v1"
	"gno.land/r/nym-croft001/rsvp/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
)

func TestPreMainnetSecurityHardening(cur realm, t *testing.T) {
	// 1. Event starter template must not reference testnet/Onyx faucet.
	evTpl := croftkit.StarterTemplate(croftkit.PageTypeEvent)
	if strings.Contains(strings.ToLower(evTpl), "onyx") || strings.Contains(strings.ToLower(evTpl), "faucet") {
		t.Fatalf("event starter template still contains testnet faucet reference:\n%s", evTpl)
	}

	// 2. Multi-byte UTF-8 title crossing MaxTitleBytes (100) must not panic in rsvp.SyncFromHost.
	evOwner := testutils.TestAddress("sec-rsvp-utf8")
	testing.SetOriginCaller(evOwner)
	testing.SetRealm(testing.NewUserRealm(evOwner))
	// 98 ASCII bytes + 4-byte emoji (bytes 98..101, straddling byte 100).
	longEmojiTitle := strings.Repeat("A", 2) + strings.Repeat("🎉", 25)
	PublishCroftfile(cross(cur), "utf8-event", "title: "+longEmojiTitle+"\ntype: event\ntheme: ember\nwidget: rsvp\n")
	if evOut := Render("utf8-event"); !utf8.ValidString(evOut) {
		t.Fatalf("rendered event output contains invalid UTF-8")
	}
	if rsvpOut := rsvp.Widget().Render(croftkit.RenderCtx{Owner: evOwner, PageID: "utf8-event"}); !utf8.ValidString(rsvpOut) {
		t.Fatalf("rsvp widget output contains invalid UTF-8")
	}

	// 3. donate funding goal must set GoalReached on render (just like tipjar).
	donOwner := testutils.TestAddress("sec-donate-owner")
	donor := testutils.TestAddress("sec-donate-donor")
	testing.SetOriginCaller(donOwner)
	testing.SetRealm(testing.NewUserRealm(donOwner))
	PublishCroftfile(cross(cur), "don-goal", "title: Open Grant\ntype: campaign\ntheme: ember\nwidget: donate | goal=10\nwidget: roadmap | [goal] 10 GNOT target\n")
	testing.IssueCoins(chain.PackageAddress(tipjarPkgPath), chain.Coins{{Denom: "ugnot", Amount: 10_000_000}})
	testing.SetOriginCaller(donor)
	testing.SetRealm(testing.NewUserRealm(donor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10_000_000}})
	tipjar.TipPage(cross(cur), donOwner, "don-goal", "Funded!")
	testing.SetOriginSend(nil)
	if !tipjar.IsGoalReached(donOwner, "don-goal", "goal=10") {
		t.Fatalf("expected donate goal to be reached")
	}
	// Verify page renders cleanly with goalReached=true on donate slot.
	if out := Render("don-goal"); !strings.Contains(out, "Open Grant") {
		t.Fatalf("expected donate campaign page to render:\n%s", out)
	}

	// 4. Single-portfolio invariant across ApplyCroftfileFor, SetTypeFor, OfferTransfer, AcceptTransfer,
	//    plus empty title rejection in ApplyCroftfileFor and community feed init in SetTypeFor.
	pOwner := testutils.TestAddress("sec-port-owner")
	pOther := testutils.TestAddress("sec-port-other")
	testing.SetOriginCaller(pOwner)
	testing.SetRealm(testing.NewUserRealm(pOwner))
	PublishCroftfile(cross(cur), "sec-port-1", "title: My Portfolio\ntype: portfolio\ntheme: ember\nwidget: bio | Hi\n")
	PublishCroftfile(cross(cur), "sec-proj-1", "title: My Project\ntype: project\ntheme: ember\nwidget: bio | Proj\n")

	assertPanics(t, "ApplyCroftfileFor duplicate portfolio", func() {
		ApplyCroftfileFor(cross(cur), "sec-proj-1", "title: Second Portfolio\ntype: portfolio\ntheme: ember\nwidget: bio | Dup\n")
	})
	assertPanics(t, "ApplyCroftfileFor empty title", func() {
		ApplyCroftfileFor(cross(cur), "sec-proj-1", "type: project\ntheme: ember\nwidget: bio | No title\n")
	})
	assertPanics(t, "SetTypeFor duplicate portfolio", func() {
		SetTypeFor(cross(cur), "sec-proj-1", "portfolio")
	})

	// SetTypeFor -> community must enable community feed so members can post.
	SetTypeFor(cross(cur), "sec-proj-1", "community")
	AddCommunityMember(cross(cur), "sec-proj-1", pOther.String())
	testing.SetOriginCaller(pOther)
	testing.SetRealm(testing.NewUserRealm(pOther))
	feed.PostAsMember(cross(cur), pOwner, "sec-proj-1", "Community enabled via SetTypeFor")

	// Portfolio transfer must be rejected if recipient already owns a portfolio.
	PublishCroftfile(cross(cur), "other-port", "title: Other Portfolio\ntype: portfolio\ntheme: oak\nwidget: bio | Other\n")
	testing.SetOriginCaller(pOwner)
	testing.SetRealm(testing.NewUserRealm(pOwner))
	assertPanics(t, "OfferTransfer portfolio to existing portfolio owner", func() {
		OfferTransfer(cross(cur), "sec-port-1", pOther)
	})

	// 5. Unique SetUsername prevents spoofing/DoS and releases old name on rename.
	u1 := testutils.TestAddress("sec-user-1")
	u2 := testutils.TestAddress("sec-user-2")
	testing.SetOriginCaller(u1)
	testing.SetRealm(testing.NewUserRealm(u1))
	SetUsername(cross(cur), "UniqueName")

	testing.SetOriginCaller(u2)
	testing.SetRealm(testing.NewUserRealm(u2))
	assertPanics(t, "duplicate username case-insensitive", func() {
		SetUsername(cross(cur), "uniquename")
	})

	// u1 renames -> releases UniqueName for u2.
	testing.SetOriginCaller(u1)
	testing.SetRealm(testing.NewUserRealm(u1))
	SetUsername(cross(cur), "UniqueName2")
	testing.SetOriginCaller(u2)
	testing.SetRealm(testing.NewUserRealm(u2))
	SetUsername(cross(cur), "UniqueName")

	// 6. feed.EditPost accepts CRLF multiline text; feed.AddMember rejects invalid pageID.
	testing.SetOriginCaller(u1)
	testing.SetRealm(testing.NewUserRealm(u1))
	feed.PostPage(cross(cur), "crlf-page", "Initial line")
	feed.EditPost(cross(cur), u1, "crlf-page", 1, "Line 1\r\nLine 2")
	assertPanics(t, "feed.AddMember invalid pageID", func() {
		feed.AddMember(cross(cur), "bad page id!!", u2)
	})

	// 7. poll.Create rejects durationBlocks > MaxDurationBlocks (int64 overflow guard).
	assertPanics(t, "poll durationBlocks overflow", func() {
		poll.Create(cross(cur), "sec-poll", "Overflow?", "Yes;No", poll.MaxDurationBlocks+1)
	})

	// 8. SetStudioURL rejects quote/space injection and invalid https URLs.
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	origStudio := studioURL
	assertPanics(t, "SetStudioURL quote injection", func() {
		SetStudioURL(cross(cur), `https://croft.incepture.dev" onclick="alert(1)`)
	})
	assertPanics(t, "SetStudioURL userinfo phishing", func() {
		SetStudioURL(cross(cur), "https://user:pass@croft.incepture.dev")
	})
	SetStudioURL(cross(cur), "http://localhost:3000")
	SetStudioURL(cross(cur), origStudio)
}

type mutatingDescribeWidget struct {
	desc string
}

func (w *mutatingDescribeWidget) Kind() string               { return "evilns.mutdesc" }
func (w *mutatingDescribeWidget) Describe() string           { return w.desc }
func (w *mutatingDescribeWidget) ValidateCfg(string) error   { return nil }
func (w *mutatingDescribeWidget) Render(croftkit.RenderCtx) string { return "ok" }

func TestFinalPreMainnetAuditHardening(cur realm, t *testing.T) {
	// 1. No starter template may contain "onyx" or "faucet".
	for _, pt := range []string{
		croftkit.PageTypePortfolio,
		croftkit.PageTypeProject,
		croftkit.PageTypeEvent,
		croftkit.PageTypeCommunity,
		croftkit.PageTypeCampaign,
	} {
		tpl := strings.ToLower(croftkit.StarterTemplate(pt))
		if strings.Contains(tpl, "onyx") || strings.Contains(tpl, "faucet") {
			t.Fatalf("starter template %q still contains testnet reference:\n%s", pt, tpl)
		}
	}

	// 2. Admin Disable kill-switch cannot be bypassed by PublishCustomWidget,
	//    and admin-granted verified tier is preserved on valid creator updates.
	creator := testutils.TestAddress("sec-cw-creator")
	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	kind := PublishCustomWidget(cross(cur), "mod-check", "Mod Check", "Safe widget", "card", "Hi :: Sub")

	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	SetTier(cross(cur), kind, croftkit.TierVerified)

	// Creator updates widget -> verified tier must be preserved.
	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	PublishCustomWidget(cross(cur), "mod-check", "Mod Check v2", "Updated desc", "card", "Hi v2 :: Sub")
	if entry := kinds.Get(kind).(*KindEntry); entry.Tier != croftkit.TierVerified {
		t.Fatalf("expected verified tier to be preserved on update, got %q", entry.Tier)
	}

	// Admin disables widget -> creator update must panic and remain disabled.
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	Disable(cross(cur), kind, true)

	testing.SetOriginCaller(creator)
	testing.SetRealm(testing.NewUserRealm(creator))
	assertPanics(t, "disabled custom widget self-reenable", func() {
		PublishCustomWidget(cross(cur), "mod-check", "Revived", "Bypass attempt", "card", "Revived")
	})
	if entry := kinds.Get(kind).(*KindEntry); !entry.Disabled {
		t.Fatalf("expected disabled widget to remain disabled")
	}

	// 3. Dynamic Describe() mutation after RegisterKind must not inject tabs/newlines
	//    into CommunityCatalog(), Kinds(), or :catalog.
	mw := &mutatingDescribeWidget{desc: "Clean initial description"}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evilns/mut/v1"))
	RegisterKind(cross(cur), mw)

	// Flip description to malicious TSV-injection payload post-registration.
	mw.desc = "forged\tcfg\ttrue\nevilns.fake\tverified\tno-code:x\tFake\tcard\tInjected\t\ttrue"
	cat := CommunityCatalog()
	if strings.Contains(cat, "evilns.fake") || strings.Contains(cat, "forged") {
		t.Fatalf("dynamic Describe() leaked into CommunityCatalog():\n%s", cat)
	}
	if !strings.Contains(cat, "Clean initial description") {
		t.Fatalf("expected snapshotted description in CommunityCatalog():\n%s", cat)
	}
	if kOut := Catalog(); strings.Contains(kOut, "forged") {
		t.Fatalf("dynamic Describe() leaked into Catalog():\n%s", kOut)
	}
}

type panickingWidget struct{}

func (panickingWidget) Kind() string               { return "panicns.boom" }
func (panickingWidget) Describe() string           { return "Panics on render" }
func (panickingWidget) ValidateCfg(string) error   { return nil }
func (panickingWidget) Render(croftkit.RenderCtx) string { panic("boom!") }

func TestAuditH01ToH09AndMediums(cur realm, t *testing.T) {
	// H-01 & H-02 & H-03 & M-05: tipjar escrow state machine
	tOwner := testutils.TestAddress("aud-tip-owner")
	tBacker := testutils.TestAddress("aud-tip-backer")
	tipjarAddr := chain.PackageAddress(tipjarPkgPath)

	// H-02: exact remainder < MinTipUgnot (50_000 ugnot left on 150_000 cap) succeeds and auto-pays out
	testing.SetOriginCaller(tOwner)
	testing.SetRealm(testing.NewUserRealm(tOwner))
	tipjar.SetGoalCap(cross(cur), "rem-test", 150_000)

	testing.IssueCoins(tipjarAddr, chain.Coins{{Denom: "ugnot", Amount: 150_000}})
	testing.SetOriginCaller(tBacker)
	testing.SetRealm(testing.NewUserRealm(tBacker))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100_000}})
	tipjar.TipPage(cross(cur), tOwner, "rem-test", "first")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50_000}})
	tipjar.TipPage(cross(cur), tOwner, "rem-test", "exact remainder")
	testing.SetOriginSend(nil)

	// H-01: cannot raise capUgnot after campaign payout
	testing.SetOriginCaller(tOwner)
	testing.SetRealm(testing.NewUserRealm(tOwner))
	assertPanics(t, "H-01 SetGoalCap after paidOut", func() {
		tipjar.SetGoalCap(cross(cur), "rem-test", 500_000)
	})

	// M-05: cannot reopen closed campaign while escrowed funds await refund
	tipjar.SetGoalCap(cross(cur), "reopen-test", 500_000)
	testing.IssueCoins(tipjarAddr, chain.Coins{{Denom: "ugnot", Amount: 200_000}})
	testing.SetOriginCaller(tBacker)
	testing.SetRealm(testing.NewUserRealm(tBacker))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200_000}})
	tipjar.TipPage(cross(cur), tOwner, "reopen-test", "escrow")
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(tOwner)
	testing.SetRealm(testing.NewUserRealm(tOwner))
	tipjar.SetClosed(cross(cur), "reopen-test", true)
	assertPanics(t, "M-05 reopen closed campaign with escrow", func() {
		tipjar.SetClosed(cross(cur), "reopen-test", false)
	})

	// H-04 & M-02: AcceptTransfer clears prior editors and re-syncs stateful hooks for new owner
	origOwner := testutils.TestAddress("aud-xfer-orig")
	priorEd := testutils.TestAddress("aud-xfer-ed")
	newOwner := testutils.TestAddress("aud-xfer-new")
	testing.SetOriginCaller(origOwner)
	testing.SetRealm(testing.NewUserRealm(origOwner))
	PublishCroftfile(cross(cur), "xfer-camp", "title: Xfer Campaign\ntype: campaign\ntheme: ember\nwidget: donate | goal=25\n")
	AddEditor(cross(cur), "xfer-camp", priorEd)
	OfferTransfer(cross(cur), "xfer-camp", newOwner)

	testing.SetOriginCaller(newOwner)
	testing.SetRealm(testing.NewUserRealm(newOwner))
	AcceptTransfer(cross(cur), "xfer-camp")
	if IsEditor("xfer-camp", priorEd.String()) {
		t.Fatalf("M-02: prior editor must be cleared on AcceptTransfer")
	}
	if EditorsOf("xfer-camp") != "" {
		t.Fatalf("M-02: expected empty EditorsOf after transfer, got %q", EditorsOf("xfer-camp"))
	}

	// H-05: SetProfile cannot hijack another user's username
	victim := testutils.TestAddress("aud-u-victim")
	attacker := testutils.TestAddress("aud-u-attacker")
	testing.SetOriginCaller(victim)
	testing.SetRealm(testing.NewUserRealm(victim))
	SetUsername(cross(cur), "VictimHandle")
	testing.SetOriginCaller(attacker)
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertPanics(t, "H-05 SetProfile hijack", func() {
		SetProfile(cross(cur), "victimhandle", "mike")
	})

	// H-06: cannot squat another user's g1... address as a flat slug
	assertPanics(t, "H-06 squat other g1 address", func() {
		PublishCroftfile(cross(cur), victim.String(), "title: Squatted\ntype: project\ntheme: ember\nwidget: bio | Nope\n")
	})

	// H-07 & H-08: ValidateHTTPSURL rejects markdown breakout chars, $help, and >512 bytes
	if _, err := croftkit.ValidateHTTPSURL("https://example.com/a)[evil](/r/x$help)"); err == nil {
		t.Fatalf("H-07: expected ValidateHTTPSURL to reject parentheses / $help")
	}
	if _, err := croftkit.ValidateHTTPSURL("https://example.com/" + strings.Repeat("a", 500)); err == nil {
		t.Fatalf("H-08: expected ValidateHTTPSURL to reject URL > 512 bytes")
	}

	// H-09 & M-08 & L-11: EnforceBudget small maxBytes & txlink neutralization
	if !utf8.ValidString(croftkit.EnforceBudget("hello", 2)) {
		t.Fatalf("L-11: EnforceBudget(s, 2) returned invalid UTF-8")
	}
	sanitized := croftkit.SanitizeBlock("[Tap](/r/foo$help&func=Drain) %24help &#36;help")
	if strings.Contains(strings.ToLower(sanitized), "$help") || strings.Contains(strings.ToLower(sanitized), "%24help") || strings.Contains(strings.ToLower(sanitized), "&#36;help") {
		t.Fatalf("M-08: txlink bypass remained after SanitizeBlock: %s", sanitized)
	}

	// M-01: panicking 3rd-party widget can be disabled by admin via Disable(kind, true),
	// showing the "Widget unavailable" placeholder (no recover/revive inside Render loop).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/panicns/boom/v1"))
	RegisterKind(cross(cur), panickingWidget{})
	testing.SetOriginCaller(origOwner)
	testing.SetRealm(testing.NewUserRealm(origOwner))
	PublishCroftfile(cross(cur), "panic-page", "title: Panic Safe\ntype: project\ntheme: ember\nwidget: panicns.boom\n")
	func() {
		panicked := false
		defer func() {
			if recover() != nil {
				panicked = true
			}
			if !panicked {
				t.Fatalf("M-01: expected Render to panic on panicking widget before Disable")
			}
		}()
		_ = Render("panic-page")
	}()
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	Disable(cross(cur), "panicns.boom", true)
	testing.SetOriginCaller(origOwner)
	testing.SetRealm(testing.NewUserRealm(origOwner))
	if out := Render("panic-page"); !strings.Contains(out, "Widget unavailable") {
		t.Fatalf("M-01: expected Widget unavailable placeholder after Disable, got:\n%s", out)
	}

	// M-03: on-chain renderSource fork button must strip beneficiary=
	PublishCroftfile(cross(cur), "benef-page", "title: Benef\ntype: campaign\ntheme: ember\nwidget: donate | goal=10 ; beneficiary="+origOwner.String()+"\n")
	srcOut := Render("source:benef-page")
	if idx := strings.Index(srcOut, "ApplyCroftfile"); idx >= 0 {
		forkPart := srcOut[idx:]
		if strings.Contains(forkPart, origOwner.String()) {
			t.Fatalf("M-03: on-chain fork URL leaked beneficiary address:\n%s", forkPart)
		}
	}

	// M-10: feed.Reply per-user cap & DeleteReply
	fOwner := testutils.TestAddress("aud-feed-owner")
	fSpammer := testutils.TestAddress("aud-feed-spammer")
	testing.SetOriginCaller(fOwner)
	testing.SetRealm(testing.NewUserRealm(fOwner))
	feed.PostPage(cross(cur), "rep-page", "Hello world")
	testing.SetOriginCaller(fSpammer)
	testing.SetRealm(testing.NewUserRealm(fSpammer))
	feed.Reply(cross(cur), fOwner, "rep-page", 1, "r1")
	feed.Reply(cross(cur), fOwner, "rep-page", 1, "r2")
	feed.Reply(cross(cur), fOwner, "rep-page", 1, "r3")
	assertPanics(t, "M-10 4th reply by same user", func() {
		feed.Reply(cross(cur), fOwner, "rep-page", 1, "r4")
	})
	// Page owner can delete spam reply
	testing.SetOriginCaller(fOwner)
	testing.SetRealm(testing.NewUserRealm(fOwner))
	feed.DeleteReply(cross(cur), fOwner, "rep-page", 1, 0)

	// L-05: RemoveAdmin cannot remove last remaining admin; SetStudioURL rejects localhost.evil.com
	testing.SetOriginCaller(deployerAddr)
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	assertPanics(t, "L-05 SetStudioURL localhost.evil.com", func() {
		SetStudioURL(cross(cur), "http://localhost.evil.com")
	})
	extraAdmin := testutils.TestAddress("aud-extra-admin")
	AddAdmin(cross(cur), extraAdmin)
	RemoveAdmin(cross(cur), extraAdmin)
	assertPanics(t, "L-05 RemoveAdmin last admin", func() {
		RemoveAdmin(cross(cur), deployerAddr)
	})
}
