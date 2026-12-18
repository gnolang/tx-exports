package croft

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/poll/v1"
)

func resetState() {
	pages = avl.Tree{}
	byOwner = avl.Tree{}
	pagesByOwner = avl.Tree{}
	pageOrder = nil
}

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

func TestApplyCroftfileAndRenderHappyPath(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	src := `title: Alice — Go dev, Lagos
theme: oak
widget: bio | Building tiny things on gno.land.
widget: links | GitHub=https://github.com/alice ; Blog=https://alice.dev
`
	if got := Validate(src); got != "ok" {
		t.Fatalf("Validate expected ok, got:\n%s", got)
	}

	ApplyCroftfile(cross(cur), src)

	handle := PageOf(alice.String())
	if handle == "" {
		t.Fatalf("expected handle for alice after ApplyCroftfile")
	}

	// Render page
	pageOut := Render(handle)
	for _, want := range []string{
		"# 💼 Alice — Go dev, Lagos",
		"Building tiny things on gno.land.",
		"[GitHub](https://github.com/alice)",
		"github.com",
		"Built with Croft",
		":source:" + handle,
	} {
		if !strings.Contains(pageOut, want) {
			t.Errorf("page render missing %q:\n%s", want, pageOut)
		}
	}

	// Render landing
	landing := Render("")
	if !strings.Contains(landing, "**Live pages:** 1") || !strings.Contains(landing, handle) {
		t.Errorf("landing missing alice's page:\n%s", landing)
	}

	// Render source + Croftfile export
	exported := Croftfile(handle)
	if !strings.Contains(exported, "title: Alice — Go dev, Lagos") || !strings.Contains(exported, "theme: oak") {
		t.Errorf("unexpected Croftfile export:\n%s", exported)
	}
	srcOut := Render("source:" + handle)
	if !strings.Contains(srcOut, "Fork this page") || !strings.Contains(srcOut, "ApplyCroftfile") || !strings.Contains(srcOut, "Fork in Croft Studio") {
		t.Errorf("source route missing fork buttons:\n%s", srcOut)
	}
	if strings.Contains(srcOut, "title%3A+") || strings.Contains(srcOut, "tags%3A+") {
		t.Errorf("source route fork URL contains '+' instead of '%%20':\n%s", srcOut)
	}
}

func TestGranularEditsAndHide(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-edits")
	testing.SetRealm(testing.NewUserRealm(alice))

	Claim(cross(cur), "")
	handle := PageOf(alice.String())

	SetTitle(cross(cur), "First Title")
	SetTheme(cross(cur), "moss")
	AddSlot(cross(cur), "bio", "Hello from moss")
	AddSlot(cross(cur), "links", "Docs=https://docs.gno.land")

	// Move slot 1 (links) up to index 0
	MoveSlot(cross(cur), 1, -1)
	p := getPage(handle)
	if len(p.Slots) != 2 || p.Slots[0].Kind != "links" || p.Slots[1].Kind != "bio" {
		t.Fatalf("unexpected slot order after MoveSlot: %+v", p.Slots)
	}

	// Remove slot 0 (links)
	RemoveSlot(cross(cur), 0)
	if len(p.Slots) != 1 || p.Slots[0].Kind != "bio" {
		t.Fatalf("unexpected slots after RemoveSlot: %+v", p.Slots)
	}

	// Hide page
	SetHidden(cross(cur), true)
	if !strings.Contains(Render(handle), "Page not found") {
		t.Fatalf("expected hidden page to render as not found")
	}
	if Croftfile(handle) != "" {
		t.Fatalf("expected hidden page Croftfile export to be empty")
	}
	if !strings.Contains(Render(""), "**Live pages:** 0") {
		t.Fatalf("expected hidden page excluded from live pages count")
	}

	// Unhide page
	SetHidden(cross(cur), false)
	if !strings.Contains(Render(handle), "First Title") {
		t.Fatalf("expected unhidden page to render again")
	}
}

func TestValidateAndCatalog(t *testing.T) {
	cat := Catalog()
	for _, want := range []string{"bio [core]", "links [core]", "guestbook [core]", "tipjar [core]", "feed [core]"} {
		if !strings.Contains(cat, want) {
			t.Fatalf("Catalog missing %q:\n%s", want, cat)
		}
	}

	// Full 5-widget Croftfile validates cleanly
	full := `title: Full Page
theme: ember
widget: bio | Hello Gno
widget: links | Gno=https://gno.land
widget: feed
widget: guestbook | max=200
widget: tipjar | amounts=1,5
`
	if got := Validate(full); got != "ok" {
		t.Fatalf("expected full 5-widget Croftfile to validate ok, got:\n%s", got)
	}

	// Unknown kind fails Validate
	bad := "title: Test\nwidget: nonexistent | foo\n"
	if got := Validate(bad); got == "ok" || !strings.Contains(got, "nonexistent") {
		t.Fatalf("expected unknown kind error, got: %q", got)
	}

	// Invalid links scheme fails Validate (T4 via Validate)
	badLink := "title: Test\nwidget: links | Evil=javascript:alert(1)\n"
	if got := Validate(badLink); got == "ok" || !strings.Contains(got, "https://") {
		t.Fatalf("expected https:// scheme error, got: %q", got)
	}
}

// TestEditByStrangerPanics covers Blueprint §8.1 T1.
func TestEditByStrangerPanics(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-owner")
	stranger := testutils.TestAddress("bob-stranger")

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "")
	SetTitle(cross(cur), "Alice's Real Page")
	AddSlot(cross(cur), "bio", "Original bio")
	aliceHandle := PageOf(alice.String())

	// Switch caller to stranger (no page of their own) -> every edit must panic.
	testing.SetRealm(testing.NewUserRealm(stranger))
	assertPanics(t, "stranger SetTitle", func() { SetTitle(cross(cur), "Hacked") })
	assertPanics(t, "stranger SetTheme", func() { SetTheme(cross(cur), "oak") })
	assertPanics(t, "stranger AddSlot", func() { AddSlot(cross(cur), "bio", "spam") })
	assertPanics(t, "stranger RemoveSlot", func() { RemoveSlot(cross(cur), 0) })
	assertPanics(t, "stranger MoveSlot", func() { MoveSlot(cross(cur), 0, 1) })
	assertPanics(t, "stranger SetHidden", func() { SetHidden(cross(cur), true) })

	// Alice's page must remain completely untouched.
	p := getPage(aliceHandle)
	if p.Title != "Alice's Real Page" || p.Hidden || len(p.Slots) != 1 || p.Slots[0].Cfg != "Original bio" {
		t.Fatalf("alice's page was modified by stranger: %+v", p)
	}
}

// TestRealmCallerRejected covers Blueprint §8.1 T2.
func TestRealmCallerRejected(cur realm, t *testing.T) {
	resetState()
	evilRealm := testing.NewCodeRealm("gno.land/r/evil/attacker")
	testing.SetRealm(evilRealm)

	assertPanics(t, "realm Claim", func() { Claim(cross(cur), "") })
	assertPanics(t, "realm ApplyCroftfile", func() { ApplyCroftfile(cross(cur), "title: Hack") })
	assertPanics(t, "realm SetTitle", func() { SetTitle(cross(cur), "Hack") })
	assertPanics(t, "realm SetTheme", func() { SetTheme(cross(cur), "oak") })
	assertPanics(t, "realm AddSlot", func() { AddSlot(cross(cur), "bio", "hi") })
	assertPanics(t, "realm RemoveSlot", func() { RemoveSlot(cross(cur), 0) })
	assertPanics(t, "realm MoveSlot", func() { MoveSlot(cross(cur), 0, 1) })
	assertPanics(t, "realm SetHidden", func() { SetHidden(cross(cur), true) })
}

// TestClaimRequiresNamespace covers Blueprint §8.1 T11.
func TestClaimRequiresNamespace(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-ns")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Claiming an unowned named handle must panic.
	assertPanics(t, "claim unowned handle", func() {
		Claim(cross(cur), "nym-someone999")
	})

	// Claiming reserved route names must panic.
	assertPanics(t, "claim reserved handle", func() {
		Claim(cross(cur), "build")
	})

	// Claiming empty handle (address alias) succeeds.
	Claim(cross(cur), "")
	if got := PageOf(alice.String()); got != alice.String()[:10] {
		t.Fatalf("expected 10-char address alias %q, got %q", alice.String()[:10], got)
	}

	// Claiming a second page for the same owner must panic.
	assertPanics(t, "double claim", func() {
		Claim(cross(cur), "")
	})
}

func TestTitleAndBioForgeryEscaped(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-xss")
	testing.SetRealm(testing.NewUserRealm(alice))

	src := `title: Alice <gno-button href="/r/x$help" label="Pwn" />
theme: ember
widget: bio | Sign here <gno-button href="/r/x$help&func=Steal" label="Tip" />
`
	ApplyCroftfile(cross(cur), src)
	out := Render(PageOf(alice.String()))
	// Strip the legitimate footer before checking for forged buttons/txlinks.
	body := strings.Split(out, "\n---\nBuilt with Croft")[0]
	if strings.Contains(body, "<gno-button") || strings.Contains(body, "$help") {
		t.Fatalf("page body failed to neutralize forged button/txlink:\n%s", body)
	}
}

// Sanity check that croftkit constants are wired cleanly.
func TestDefaultThemeIsEmber(t *testing.T) {
	if croftkit.DefaultTheme != "ember" {
		t.Fatalf("unexpected default theme: %q", croftkit.DefaultTheme)
	}
}

func TestM3RoutesAndAdminGates(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-m3")
	testing.SetRealm(testing.NewUserRealm(alice))

	ApplyCroftfile(cross(cur), "title: M3 Page\ntheme: ember\nwidget: bio | Hi\nwidget: feed\n")
	h := PageOf(alice.String())

	// :build route redirects to Croft Studio and exposes AI agent / gnomcp endpoints
	buildOut := Render("build")
	for _, want := range []string{"Croft Studio", "gnomcp", "PublishCroftfile", "SetUsername", studioURL} {
		if !strings.Contains(buildOut, want) {
			t.Errorf("build route missing %q:\n%s", want, buildOut)
		}
	}

	// :edit:<handle> route has MoveSlot and RemoveSlot controls
	editOut := Render("edit:" + h)
	for _, want := range []string{"Croft Studio", studioURL + "?edit=" + h, "PublishCroftfile", "AddEditor"} {
		if !strings.Contains(editOut, want) {
			t.Errorf("edit route missing %q:\n%s", want, editOut)
		}
	}

	// :catalog route differentiates intrinsic widgets from community widgets
	catOut := Render("catalog")
	for _, want := range []string{"Widget Catalog", "## Intrinsic widgets", "## Community widgets", "`bio`", "`links`", "`guestbook`", "`tipjar`", "`feed`", "`core`"} {
		if !strings.Contains(catOut, want) {
			t.Errorf("catalog route missing %q:\n%s", want, catOut)
		}
	}
	if got := formatCommunityWidgetTitle("g1e8twylmkrc6zexu3mpueuah2xu7t7h085x8acy.block-countdown"); got != "Block Countdown" {
		t.Errorf("formatCommunityWidgetTitle expected %q, got %q", "Block Countdown", got)
	}
	if got := formatCommunityWidgetTitle("nym-croft002.roll"); got != "Roll" {
		t.Errorf("formatCommunityWidgetTitle expected %q, got %q", "Roll", got)
	}

	// :metrics route reports external pages and unique actors
	metOut := Render("metrics")
	for _, want := range []string{"Croft Metrics", "Visible pages (external) | 1", "ApplyCroftfile"} {
		if !strings.Contains(metOut, want) {
			t.Errorf("metrics route missing %q:\n%s", want, metOut)
		}
	}

	// Non-admin cannot call Disable or SetTier
	assertPanics(t, "stranger Disable", func() { Disable(cross(cur), "bio", true) })
	assertPanics(t, "stranger SetTier", func() { SetTier(cross(cur), "bio", croftkit.TierCommunity) })

	// Admin cannot change tier of a core widget
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	assertPanics(t, "admin SetTier on core", func() { SetTier(cross(cur), "bio", croftkit.TierCommunity) })
}

func TestMultiPageCreationAndLimit(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-multi")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Creating sub-page before primary page must panic.
	assertPanics(t, "CreatePage without primary", func() {
		CreatePage(cross(cur), "project")
	})

	Claim(cross(cur), "")
	primary := PageOf(alice.String())

	// Create 9 sub-pages (total 10 = MaxPagesPerOwner).
	slugs := []string{"project", "meetup", "dao", "grant", "blog", "docs", "demo", "bounty", "guild"}
	for _, s := range slugs {
		got := CreatePage(cross(cur), s)
		if got != primary+"/"+s {
			t.Fatalf("expected %q, got %q", primary+"/"+s, got)
		}
	}

	// Duplicate slug panics, and 11th page exceeds MaxPagesPerOwner.
	assertPanics(t, "duplicate sub-page", func() {
		CreatePage(cross(cur), "project")
	})
	assertPanics(t, "exceed MaxPagesPerOwner", func() {
		CreatePage(cross(cur), "eleventh")
	})

	all := PagesOf(alice.String())
	if !strings.Contains(all, primary+"/meetup") || !strings.Contains(all, primary+"/guild") {
		t.Fatalf("PagesOf missing sub-pages:\n%s", all)
	}
}

func TestE2PageTypesTagsTemplatesAndPureWidgets(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-e2")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Every starter template (and all 3 project template variants) must pass Validate().
	for _, pt := range croftkit.AllPageTypes() {
		if got := Validate(croftkit.StarterTemplate(pt)); got != "ok" {
			t.Fatalf("Validate(StarterTemplate(%q)) failed:\n%s", pt, got)
		}
	}
	for _, pv := range croftkit.ProjectTemplateVariants() {
		if got := Validate(croftkit.ProjectStarterTemplate(pv)); got != "ok" {
			t.Fatalf("Validate(ProjectStarterTemplate(%q)) failed:\n%s", pv, got)
		}
	}

	// Apply the technical project starter template and verify rendered type, tags, and pure widgets.
	ApplyCroftfile(cross(cur), croftkit.StarterTemplate(croftkit.PageTypeProject))
	h := PageOf(alice.String())
	out := Render(h)
	for _, want := range []string{"🚀 Project", "`#systems`", "<gno-frame>", "### Selected Works", "### Roadmap", "**done:**", "**active:**"} {
		if !strings.Contains(out, want) {
			t.Errorf("project page render missing %q:\n%s", want, out)
		}
	}

	// SetStyleFor updates button style and card density cleanly.
	SetStyleFor(cross(cur), h, croftkit.ButtonStyleOutline, croftkit.CardStyleCompact)
	cfStyled := Croftfile(h)
	if !strings.Contains(cfStyled, "buttons: outline") || !strings.Contains(cfStyled, "cards: compact") {
		t.Fatalf("Croftfile export missing buttons/cards styles:\n%s", cfStyled)
	}

	// SetTypeFor and SetTagsFor work and round-trip through Croftfile().
	SetTypeFor(cross(cur), h, croftkit.PageTypeEvent)
	SetTagsFor(cross(cur), h, "meetup, lagos")
	cf := Croftfile(h)
	if !strings.Contains(cf, "type: event") || !strings.Contains(cf, "tags: meetup, lagos") {
		t.Fatalf("Croftfile export missing updated type/tags:\n%s", cf)
	}

	// Catalog lists all 6 new pure widgets.
	catOut := Render("catalog")
	for _, kind := range []string{"`hero`", "`showcase`", "`roadmap`", "`faq`", "`callout`", "`code`"} {
		if !strings.Contains(catOut, kind) {
			t.Errorf("catalog missing E2 widget %s:\n%s", kind, catOut)
		}
	}

	// :build route redirects builders to Croft Studio (no longer builds via gnoweb)
	buildOut := Render("build")
	if strings.Contains(buildOut, "no AI agent") {
		t.Errorf("build route should not say 'no AI agent':\n%s", buildOut)
	}
	if !strings.Contains(buildOut, "Open Croft Studio") {
		t.Errorf("build route missing Croft Studio redirect:\n%s", buildOut)
	}
}

func TestE4DirectoryFilteringTagsAndActivityRanking(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("e4-alice")
	bob := testutils.TestAddress("e4-bob")

	// Deployer (team wallet) creates a page -> should appear in :dir, excluded from :dir/active.
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	ApplyCroftfile(cross(cur), "title: Team Seed Hub\ntype: project\ntags: gno, team\ntheme: ember\nwidget: bio | Seed\n")

	// Alice creates a project page and an event sub-page.
	testing.SetRealm(testing.NewUserRealm(alice))
	ApplyCroftfile(cross(cur), "title: Alice Project\ntype: project\ntags: gno, defi\ntheme: oak\nwidget: bio | Project\n")
	evSlug := CreatePage(cross(cur), "meetup")
	ApplyCroftfileFor(cross(cur), evSlug, "title: Lagos Meetup\ntype: event\ntags: meetup, gno\ntheme: moss\nwidget: bio | Event\n")

	// Bob creates a hidden page (must not appear in any directory view).
	testing.SetRealm(testing.NewUserRealm(bob))
	ApplyCroftfile(cross(cur), "title: Secret Draft\ntype: campaign\ntags: secret\ntheme: ember\nwidget: bio | Draft\n")
	SetHidden(cross(cur), true)

	// :dir lists all 3 visible pages and tag cloud, excludes hidden page.
	dirAll := Render("dir")
	for _, want := range []string{"Croft Directory", "Alice Project", "Lagos Meetup", "Team Seed Hub", "`#gno`", "`#defi`"} {
		if !strings.Contains(dirAll, want) {
			t.Errorf(":dir missing %q:\n%s", want, dirAll)
		}
	}
	if strings.Contains(dirAll, "Secret Draft") {
		t.Fatalf(":dir leaked hidden page:\n%s", dirAll)
	}

	// :dir/event shows only event pages.
	dirEv := Render("dir/event")
	if !strings.Contains(dirEv, "Lagos Meetup") || strings.Contains(dirEv, "Alice Project") {
		t.Fatalf(":dir/event filter unexpected:\n%s", dirEv)
	}

	// :dir/tag/defi shows only Alice Project.
	dirTag := Render("dir/tag/defi")
	if !strings.Contains(dirTag, "Alice Project") || strings.Contains(dirTag, "Lagos Meetup") {
		t.Fatalf(":dir/tag/defi filter unexpected:\n%s", dirTag)
	}

	// :dir/active excludes team wallets (Team Seed Hub) and lists external pages.
	dirActive := Render("dir/active")
	if strings.Contains(dirActive, "Team Seed Hub") {
		t.Fatalf(":dir/active failed to exclude team wallet page:\n%s", dirActive)
	}
	if !strings.Contains(dirActive, "Alice Project") || !strings.Contains(dirActive, "Lagos Meetup") {
		t.Fatalf(":dir/active missing external pages:\n%s", dirActive)
	}

	// Landing page includes directory browse navigation and <gno-frame> hero.
	landing := Render("")
	for _, want := range []string{"<gno-frame>", "Explore directory", "🔥 Most Active", "🚀 Projects"} {
		if !strings.Contains(landing, want) {
			t.Errorf("landing missing %q:\n%s", want, landing)
		}
	}
}

// TestEditorsAndPrivilegeEscalationT13 covers E1 security threat T13:
// editors can update content/slots on a page, but cannot hide/unpublish,
// manage editors, or transfer ownership.
func TestEditorsAndPrivilegeEscalationT13(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-ed-owner")
	bob := testutils.TestAddress("bob-editor")
	carol := testutils.TestAddress("carol-stranger")

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "")
	sub := CreatePage(cross(cur), "hackathon")

	// Stranger cannot add editor or edit.
	testing.SetRealm(testing.NewUserRealm(carol))
	assertPanics(t, "stranger AddEditor", func() { AddEditor(cross(cur), sub, bob) })
	assertPanics(t, "stranger SetTitleFor", func() { SetTitleFor(cross(cur), sub, "Hijack") })

	// Owner adds Bob as editor.
	testing.SetRealm(testing.NewUserRealm(alice))
	AddEditor(cross(cur), sub, bob)
	if !IsEditor(sub, bob.String()) {
		t.Fatalf("expected bob to be editor of %s", sub)
	}

	// Bob CAN edit content and slots.
	testing.SetRealm(testing.NewUserRealm(bob))
	SetTitleFor(cross(cur), sub, "Gnome Tavern Hub")
	SetThemeFor(cross(cur), sub, "moss")
	AddSlotFor(cross(cur), sub, "bio", "Co-edited by Bob")
	AddSlotFor(cross(cur), sub, "feed", "")
	MoveSlotFor(cross(cur), sub, 1, -1)
	RemoveSlotFor(cross(cur), sub, 1)

	out := Render(sub)
	if !strings.Contains(out, "Gnome Tavern Hub") {
		t.Fatalf("expected editor title in render:\n%s", out)
	}

	// T13: Editor CANNOT hide, manage editors, or offer ownership transfer.
	assertPanics(t, "T13 editor SetHiddenFor", func() { SetHiddenFor(cross(cur), sub, true) })
	assertPanics(t, "T13 editor AddEditor", func() { AddEditor(cross(cur), sub, carol) })
	assertPanics(t, "T13 editor RemoveEditor", func() { RemoveEditor(cross(cur), sub, bob) })
	assertPanics(t, "T13 editor OfferTransfer", func() { OfferTransfer(cross(cur), sub, bob) })

	// Owner revokes Bob; Bob can no longer edit.
	testing.SetRealm(testing.NewUserRealm(alice))
	RemoveEditor(cross(cur), sub, bob)
	if IsEditor(sub, bob.String()) {
		t.Fatalf("expected bob to be removed as editor")
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	assertPanics(t, "revoked editor SetTitleFor", func() { SetTitleFor(cross(cur), sub, "After revoke") })
}

func TestTwoStepOwnershipTransfer(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-xfer")
	bob := testutils.TestAddress("bob-xfer")
	carol := testutils.TestAddress("carol-xfer")

	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), "")
	sub := CreatePage(cross(cur), "dao")

	// Offer and cancel.
	OfferTransfer(cross(cur), sub, bob)
	if PendingOwnerOf(sub) != bob.String() {
		t.Fatalf("expected pending owner bob, got %q", PendingOwnerOf(sub))
	}
	OfferTransfer(cross(cur), sub, "")
	if PendingOwnerOf(sub) != "" {
		t.Fatalf("expected cleared pending owner, got %q", PendingOwnerOf(sub))
	}

	// Offer to Bob; Carol cannot accept.
	OfferTransfer(cross(cur), sub, bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	assertPanics(t, "wrong recipient AcceptTransfer", func() {
		AcceptTransfer(cross(cur), sub)
	})

	// Bob accepts transfer.
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptTransfer(cross(cur), sub)
	if OwnerOf(sub) != bob.String() {
		t.Fatalf("expected new owner bob, got %q", OwnerOf(sub))
	}
	if PendingOwnerOf(sub) != "" {
		t.Fatalf("expected pending owner cleared after accept")
	}
	if !strings.Contains(PagesOf(bob.String()), sub) {
		t.Fatalf("expected %s in bob's PagesOf, got %q", sub, PagesOf(bob.String()))
	}
	if strings.Contains(PagesOf(alice.String()), sub) {
		t.Fatalf("expected %s removed from alice's PagesOf, got %q", sub, PagesOf(alice.String()))
	}

	// Old owner Alice can no longer edit; new owner Bob can.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanics(t, "old owner SetTitleFor", func() { SetTitleFor(cross(cur), sub, "Stale") })

	testing.SetRealm(testing.NewUserRealm(bob))
	SetTitleFor(cross(cur), sub, "Bob's DAO Hub")
	SetHiddenFor(cross(cur), sub, false)
}

func TestOneTxRSVPAndSinglePortfolioLimit(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-rsvp-port")
	testing.SetRealm(testing.NewUserRealm(alice))

	// 1. Publishing an event with widget: rsvp | cap=75 auto-configures RSVP in 1 tx.
	evSrc := "title: Lagos Gno Meetup\ntype: event\ntheme: oak\nwidget: rsvp | cap=75\n"
	evH := PublishCroftfile(cross(cur), "lagos-meetup", evSrc)
	evOut := Render(evH)
	if strings.Contains(evOut, "Event not configured yet") {
		t.Fatalf("expected 1-tx auto-configured RSVP, got unconfigured state:\n%s", evOut)
	}
	if !strings.Contains(evOut, "0 / 75 seats") || !strings.Contains(evOut, "Lagos Gno Meetup") {
		t.Fatalf("expected 75-seat RSVP in event render:\n%s", evOut)
	}

	// 2. First portfolio succeeds, updating it succeeds, 2nd portfolio panics.
	port1 := PublishCroftfile(cross(cur), "alice-dev", "title: Alice Dev\ntype: portfolio\ntheme: ember\n")
	if PortfolioOf(alice.String()) != port1 {
		t.Fatalf("PortfolioOf = %q, want %q", PortfolioOf(alice.String()), port1)
	}
	PublishCroftfile(cross(cur), "alice-dev", "title: Alice Senior Dev\ntype: portfolio\ntheme: moss\n")
	assertPanics(t, "second portfolio page rejected", func() {
		PublishCroftfile(cross(cur), "alice-second", "title: Second Portfolio\ntype: portfolio\ntheme: ember\n")
	})
	// Non-portfolio pages remain allowed up to MaxPagesPerOwner.
	PublishCroftfile(cross(cur), "alice-guild", "title: Alice Guild\ntype: community\ntheme: moss\n")
}

func TestSecurityAuditHardeningGuards(cur realm, t *testing.T) {
	resetState()
	owner := testutils.TestAddress("sec-owner")
	editor := testutils.TestAddress("sec-editor")
	voter := testutils.TestAddress("sec-voter")

	// 1. Owner publishes a campaign with donate + poll
	testing.SetRealm(testing.NewUserRealm(owner))
	src := "title: Security Campaign\ntype: campaign\ntheme: ember\nwidget: bio | Original bio\nwidget: donate | amounts=1,5 ; goal=10\nwidget: poll | Best feature? :: Escrow ; Polls\n"
	h := PublishCroftfile(cross(cur), "sec-campaign", src)
	AddEditor(cross(cur), h, editor)

	// 2. Editor CANNOT add, edit, remove, or alter donate/tipjar via any entrypoint
	testing.SetRealm(testing.NewUserRealm(editor))
	assertPanics(t, "editor EditSlotFor on donate", func() {
		EditSlotFor(cross(cur), h, 1, "amounts=1,5 ; goal=1 ; beneficiary="+editor.String())
	})
	assertPanics(t, "editor AddSlotFor tipjar", func() {
		AddSlotFor(cross(cur), h, "tipjar", "amounts=1,5 ; beneficiary="+editor.String())
	})
	assertPanics(t, "editor RemoveSlotFor donate", func() {
		RemoveSlotFor(cross(cur), h, 1)
	})
	assertPanics(t, "editor PublishCroftfile changing donate beneficiary", func() {
		badSrc := "title: Security Campaign\ntype: campaign\ntheme: ember\nwidget: bio | Updated bio\nwidget: donate | amounts=1,5 ; goal=10 ; beneficiary=" + editor.String() + "\nwidget: poll | Best feature? :: Escrow ; Polls\n"
		PublishCroftfile(cross(cur), h, badSrc)
	})

	// Editor CAN update bio when donate slot is preserved unchanged
	okSrc := "title: Security Campaign\ntype: campaign\ntheme: ember\nwidget: bio | Updated bio by editor\nwidget: donate | amounts=1,5 ; goal=10\nwidget: poll | Best feature? :: Escrow ; Polls\n"
	PublishCroftfile(cross(cur), h, okSrc)

	// 3. Poll votes are preserved when the page is updated via PublishCroftfile (MEDIUM-3)
	testing.SetRealm(testing.NewUserRealm(voter))
	poll.Vote(cross(cur), owner, h, 0)
	if poll.VoteCount(owner, h) != 1 {
		t.Fatalf("expected 1 poll vote before update, got %d", poll.VoteCount(owner, h))
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	updSrc := "title: Security Campaign v2\ntype: campaign\ntheme: ember\nwidget: bio | New bio\nwidget: donate | amounts=1,5 ; goal=10\nwidget: poll | Best feature? :: Escrow ; Polls\n"
	PublishCroftfile(cross(cur), h, updSrc)
	if poll.VoteCount(owner, h) != 1 {
		t.Fatalf("expected poll vote to be preserved after page update, got %d", poll.VoteCount(owner, h))
	}
}

func TestPublishCustomWidgetAndCommunityCatalog(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-widget")
	bob := testutils.TestAddress("bob-widget")

	testing.SetRealm(testing.NewUserRealm(alice))
	kind := PublishCustomWidget(
		cross(cur),
		"release-notes",
		"Release Notes",
		"Highlights the latest release version and changelog bullets",
		"list",
		"v1.2 Shipped :: Faster renders and escrow refunds :: Added ClaimRefund ; Preserved poll votes :: Read Docs=https://gno.land",
	)
	if kind != "community.release-notes" {
		t.Fatalf("expected community.release-notes, got %q", kind)
	}

	cat := CommunityCatalog()
	if !strings.Contains(cat, "community.release-notes\tcommunity\tno-code:") {
		t.Fatalf("expected community.release-notes in CommunityCatalog, got:\n%s", cat)
	}

	// Another user cannot hijack Alice's custom widget slug
	testing.SetRealm(testing.NewUserRealm(bob))
	assertPanics(t, "bob hijack custom widget", func() {
		PublishCustomWidget(cross(cur), "release-notes", "Hijack", "Evil", "card", "Hack")
	})

	// PublishCustomWidgetWithOptions sets allowMultiple=true in CommunityCatalog.
	multiKind := PublishCustomWidgetWithOptions(
		cross(cur),
		"note-box",
		"Note Box",
		"Reusable note block",
		"callout",
		"Note :: Hello",
		true,
	)
	if multiKind != "community.note-box" {
		t.Fatalf("expected community.note-box, got %q", multiKind)
	}
	catAfter := CommunityCatalog()
	if !strings.Contains(catAfter, "community.note-box\t") || !strings.Contains(catAfter, "Note :: Hello\ttrue") {
		t.Fatalf("CommunityCatalog missing allowMultiple=true for note-box:\n%s", catAfter)
	}
	if !strings.Contains(catAfter, "\tfalse\n") {
		t.Fatalf("CommunityCatalog missing allowMultiple=false for default widget:\n%s", catAfter)
	}

	// Bob CAN add Alice's published community widget to his own page in 1 tx
	src := "title: Bob Project\ntype: project\ntheme: ember\nwidget: community.release-notes\n"
	h := PublishCroftfile(cross(cur), "bob-proj", src)
	out := Render(h)
	if !strings.Contains(out, "Shipped") || !strings.Contains(out, "Added ClaimRefund") || !strings.Contains(out, "<gno-foreign") {
		t.Fatalf("expected custom community widget content in rendered page, got:\n%s", out)
	}
}

func TestNoCodeWidgetGnowebElements(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice-rich")
	testing.SetRealm(testing.NewUserRealm(alice))
	kind := PublishCustomWidget(
		cross(cur),
		"rich-elements",
		"Rich Elements",
		"Tests gnoweb-supported Markdown elements.",
		"card",
		"Overview :: Built for gnoweb :: [h] Section ; [p] Plain copy ; [x] Done ; [ ] Todo ; [q] Note ; [c] gno test ; [hr] ; Key | Val",
	)
	entry := kinds.Get(kind).(*KindEntry)
	out := entry.W.Render(croftkit.RenderCtx{Cfg: ""})
	for _, want := range []string{
		"#### Section",
		"Plain copy",
		"- [x] Done",
		"- [ ] Todo",
		"> Note",
		"`gno test`",
		"---",
		"- **Key:** Val",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("expected rendered widget to contain %q, got:\n%s", want, out)
		}
	}
}
