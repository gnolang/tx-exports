package signpost

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

var (
	alice = chain.PackageAddress("signpost-test/alice")
	bob   = chain.PackageAddress("signpost-test/bob")
	carol = chain.PackageAddress("signpost-test/carol")
)

// reset clears realm state so every test starts from an empty Signpost.
func reset() {
	pages = avl.NewTree()
	owners = avl.NewTree()
	recent = avl.NewTree()
	seq = 0
	totalCheers, totalSignatures, totalTips, totalReleased = 0, 0, 0, 0
	totalTipUgnot = 0
}

// mustPanic runs f and fails unless it panics with a message containing want.
// revive catches panics that cross the realm boundary, which recover cannot.
func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Errorf("expected a panic containing %q, got none", want)
		return
	}
	msg := ""
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "<non-string panic>"
	}
	if !strings.Contains(msg, want) {
		t.Errorf("panic %q does not contain %q", msg, want)
	}
}

func TestRegister(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada Lovelace")

	if !Exists("ada") || Count() != 1 {
		t.Fatalf("page not created")
	}
	if HandleOf(alice) != "ada" || OwnerOf("ada") != alice {
		t.Errorf("owner lookup broken: %q %q", HandleOf(alice), OwnerOf("ada"))
	}
	p, ok := ProfileOf("ada")
	if !ok || p.Name != "Ada Lovelace" || p.Theme != "tavern" || p.AvatarSeed != "ada" {
		t.Errorf("unexpected profile: %+v", p)
	}
	if DisplayName(alice) != "@ada" {
		t.Errorf("DisplayName = %q", DisplayName(alice))
	}
	if DisplayName(bob) == "@ada" || !strings.Contains(DisplayName(bob), "…") {
		t.Errorf("address without a page should show a short address, got %q", DisplayName(bob))
	}

	// One page per address.
	mustPanic(t, "already have a page", func() { Register(cross(cur), "ada2", "") })

	// Handle taken.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "is taken", func() { Register(cross(cur), "ada", "") })

	// Empty name falls back to the handle.
	Register(cross(cur), "bob_builds", "")
	if p, _ := ProfileOf("bob_builds"); p.Name != "bob_builds" {
		t.Errorf("empty name should default to the handle, got %q", p.Name)
	}
}

func TestHandleRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(carol))
	bad := map[string]string{
		"ab":                          "3 to 24",
		"this-handle-is-far-too-long": "3 to 24",
		"Ada":                         "lowercase letter",
		"9lives":                      "lowercase letter",
		"ada lovelace":                "only use",
		"ada!":                        "only use",
		"ada-":                        "cannot end",
		"admin":                       "reserved",
		"themes":                      "reserved",
		"directory":                   "reserved",
	}
	for h, want := range bad {
		handle := h
		mustPanic(t, want, func() { Register(cross(cur), handle, "") })
	}
	if Count() != 0 {
		t.Fatalf("a bad handle was accepted")
	}
	Register(cross(cur), "c4rol-x_1", "")
	if !Exists("c4rol-x_1") {
		t.Errorf("valid handle refused")
	}
}

func TestProfileEdits(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "call Register first", func() { SetBio(cross(cur), "hi") })
	Register(cross(cur), "ada", "Ada")

	SetProfile(cross(cur), "  Countess Ada  ", "First programmer.\nLoves engines.", "midnight")
	p, _ := ProfileOf("ada")
	if p.Name != "Countess Ada" || p.Bio != "First programmer. Loves engines." || p.Theme != "midnight" {
		t.Errorf("SetProfile result: %+v", p)
	}

	SetProfile(cross(cur), "Ada", "Bio", "") // empty theme keeps the current one
	if p, _ := ProfileOf("ada"); p.Theme != "midnight" {
		t.Errorf("empty theme should keep midnight, got %q", p.Theme)
	}

	SetTheme(cross(cur), "NEON")
	if p, _ := ProfileOf("ada"); p.Theme != "neon" {
		t.Errorf("theme should be case-insensitive, got %q", p.Theme)
	}
	mustPanic(t, "unknown theme", func() { SetTheme(cross(cur), "beige") })

	SetName(cross(cur), "")
	if p, _ := ProfileOf("ada"); p.Name != "ada" {
		t.Errorf("empty name should reset to the handle, got %q", p.Name)
	}
	mustPanic(t, "name is too long", func() { SetName(cross(cur), strings.Repeat("a", MaxNameLen+1)) })
	mustPanic(t, "bio is too long", func() { SetBio(cross(cur), strings.Repeat("b", MaxBioLen+1)) })

	SetAvatar(cross(cur), "lucky")
	if p, _ := ProfileOf("ada"); p.AvatarSeed != "lucky" {
		t.Errorf("avatar seed = %q", p.AvatarSeed)
	}
	SetAvatar(cross(cur), "")
	if p, _ := ProfileOf("ada"); p.AvatarSeed != "ada" {
		t.Errorf("empty seed should reset to the handle, got %q", p.AvatarSeed)
	}
}

func TestLinks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")

	AddLink(cross(cur), "Blog", "https://ada.example")
	AddLink(cross(cur), "GitHub", "https://github.com/ada")
	AddLink(cross(cur), "My realm", "/r/ada/home")
	labels := func() string {
		p, _ := ProfileOf("ada")
		out := []string{}
		for _, l := range p.Links {
			out = append(out, l.Label)
		}
		return strings.Join(out, ",")
	}
	if got := labels(); got != "Blog,GitHub,My realm" {
		t.Fatalf("links = %s", got)
	}

	MoveLink(cross(cur), 3, 1)
	if got := labels(); got != "My realm,Blog,GitHub" {
		t.Errorf("after MoveLink(3,1): %s", got)
	}
	MoveLink(cross(cur), 1, 3)
	if got := labels(); got != "Blog,GitHub,My realm" {
		t.Errorf("after MoveLink(1,3): %s", got)
	}

	UpdateLink(cross(cur), 2, "Code", "https://github.com/ada?tab=repositories")
	if got := labels(); got != "Blog,Code,My realm" {
		t.Errorf("after UpdateLink: %s", got)
	}

	RemoveLink(cross(cur), 1)
	if got := labels(); got != "Code,My realm" {
		t.Errorf("after RemoveLink: %s", got)
	}
	mustPanic(t, "no link number 5", func() { RemoveLink(cross(cur), 5) })
	mustPanic(t, "no link number 0", func() { MoveLink(cross(cur), 0, 1) })

	// Dangerous or broken links are refused.
	mustPanic(t, "must start with", func() { AddLink(cross(cur), "x", "javascript:alert") })
	mustPanic(t, "not allowed", func() { AddLink(cross(cur), "x", "javascript:alert(1)") })
	mustPanic(t, "not allowed", func() { AddLink(cross(cur), "x", "https://a.com/)[y](https://evil.com") })
	mustPanic(t, "label is empty", func() { AddLink(cross(cur), "  ", "https://a.com") })
	mustPanic(t, "label is too long", func() { AddLink(cross(cur), strings.Repeat("l", MaxLabelLen+1), "https://a.com") })

	// At most MaxLinks links.
	for i := 0; i < MaxLinks-2; i++ {
		AddLink(cross(cur), "Link "+itoa(i), "https://example.com/"+itoa(i))
	}
	mustPanic(t, "at most 12 links", func() { AddLink(cross(cur), "one too many", "https://a.com") })

	// Only the owner edits: bob has no page, so he cannot touch ada's links.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "call Register first", func() { RemoveLink(cross(cur), 1) })
}

func TestCheer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")
	mustPanic(t, "own page", func() { Cheer(cross(cur), "ada") })

	testing.SetRealm(testing.NewUserRealm(bob))
	Cheer(cross(cur), "ada")
	mustPanic(t, "already cheered", func() { Cheer(cross(cur), "ada") })
	testing.SetRealm(testing.NewUserRealm(carol))
	Cheer(cross(cur), "ADA ") // handles are matched case-insensitively
	mustPanic(t, "no page called", func() { Cheer(cross(cur), "nobody") })

	if p, _ := ProfileOf("ada"); p.Cheers != 2 {
		t.Errorf("cheers = %d, want 2", p.Cheers)
	}
	if !HasCheered("ada", bob) || HasCheered("ada", alice) {
		t.Errorf("HasCheered is wrong")
	}
	if totalCheers != 2 {
		t.Errorf("totalCheers = %d", totalCheers)
	}
}

func TestGuestbook(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")

	testing.SetRealm(testing.NewUserRealm(bob))
	Sign(cross(cur), "ada", "Great page!")
	mustPanic(t, "slow down", func() { Sign(cross(cur), "ada", "spam") })
	testing.SkipHeights(SignCooldown)
	Sign(cross(cur), "ada", "")
	mustPanic(t, "message is too long", func() {
		testing.SkipHeights(SignCooldown)
		Sign(cross(cur), "ada", strings.Repeat("m", MaxMessageLen+1))
	})

	p := getPage("ada")
	if len(p.Guestbook) != 2 || p.Signatures != 2 {
		t.Fatalf("guestbook has %d entries, %d signatures", len(p.Guestbook), p.Signatures)
	}
	if p.Guestbook[1].Message != defaultSignTxt || p.Guestbook[0].Author != bob {
		t.Errorf("unexpected entries: %+v", p.Guestbook)
	}

	// The owner removes the newest message (number 1).
	testing.SetRealm(testing.NewUserRealm(alice))
	RemoveEntry(cross(cur), 1)
	if len(p.Guestbook) != 1 || p.Guestbook[0].Message != "Great page!" {
		t.Errorf("RemoveEntry removed the wrong entry: %+v", p.Guestbook)
	}
	mustPanic(t, "no guestbook entry number 2", func() { RemoveEntry(cross(cur), 2) })

	// Old entries roll off at MaxGuestbook.
	testing.SetRealm(testing.NewUserRealm(carol))
	for i := 0; i < MaxGuestbook+5; i++ {
		testing.SkipHeights(SignCooldown)
		Sign(cross(cur), "ada", "msg "+itoa(i))
	}
	if len(p.Guestbook) != MaxGuestbook {
		t.Errorf("guestbook kept %d entries, want %d", len(p.Guestbook), MaxGuestbook)
	}
	if last := p.Guestbook[len(p.Guestbook)-1].Message; last != "msg "+itoa(MaxGuestbook+4) {
		t.Errorf("newest entry = %q", last)
	}
}

func TestTip(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")

	realmAddr := chain.PackageAddress(selfPath)
	bnk := banker.NewReadonlyBanker()
	before := bnk.GetCoin(alice, "ugnot")

	testing.SetRealm(testing.NewUserRealm(bob))
	send := chain.NewCoins(chain.NewCoin("ugnot", 2500000))
	testing.IssueCoins(realmAddr, send)
	testing.SetOriginSend(send)
	Tip(cross(cur), "ada", "for the tavern")

	if got := bnk.GetCoin(alice, "ugnot") - before; got != 2500000 {
		t.Errorf("owner received %d ugnot, want 2500000", got)
	}
	if left := bnk.GetCoin(realmAddr, "ugnot"); left != 0 {
		t.Errorf("realm kept %d ugnot, it should keep nothing", left)
	}
	p, _ := ProfileOf("ada")
	if p.TipTotal != 2500000 || p.TipCount != 1 || totalTips != 1 {
		t.Errorf("tip not recorded: total=%d count=%d", p.TipTotal, p.TipCount)
	}

	// Too small, wrong coin, and tipping yourself are refused.
	tiny := chain.NewCoins(chain.NewCoin("ugnot", 10))
	testing.SetOriginSend(tiny)
	mustPanic(t, "smallest tip", func() { Tip(cross(cur), "ada", "") })

	testing.SetOriginSend(chain.NewCoins())
	mustPanic(t, "attach GNOT", func() { Tip(cross(cur), "ada", "") })

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ufoo", 5000000)))
	mustPanic(t, "attach GNOT", func() { Tip(cross(cur), "ada", "") })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(send)
	mustPanic(t, "own page", func() { Tip(cross(cur), "ada", "") })

	// Regression: another realm must not be able to tip with coins the
	// wallet attached for something else in the same transaction.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/tipjar"))
	testing.SetOriginSend(send)
	mustPanic(t, "directly from a wallet", func() { Tip(cross(cur), "ada", "") })
}

func TestTransferAndRelease(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "bob", "Bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "already owns a page", func() { Transfer(cross(cur), bob) })
	Transfer(cross(cur), carol)
	if OwnerOf("ada") != carol || HandleOf(alice) != "" || HandleOf(carol) != "ada" {
		t.Fatalf("transfer did not move ownership")
	}
	mustPanic(t, "call Register first", func() { SetBio(cross(cur), "still mine?") })

	testing.SetRealm(testing.NewUserRealm(carol))
	SetBio(cross(cur), "new owner")
	mustPanic(t, "pass your handle", func() { Release(cross(cur), "wrong") })
	Release(cross(cur), "ada")
	if Exists("ada") || HandleOf(carol) != "" || Count() != 1 {
		t.Errorf("release did not free the handle")
	}

	// The freed handle can be claimed again.
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada again")
	if OwnerOf("ada") != alice {
		t.Errorf("freed handle not claimable")
	}
}

func TestModeration(cur realm, t *testing.T) {
	reset()
	// Unit tests have no deployer, so pick the admin explicitly.
	admin = chain.PackageAddress("signpost-test/admin")
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada")

	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "only the Signpost admin", func() { SetHidden(cross(cur), "ada", true) })
	mustPanic(t, "only the Signpost admin", func() { SetAdmin(cross(cur), bob) })

	testing.SetRealm(testing.NewUserRealm(Admin()))
	SetHidden(cross(cur), "ada", true)
	if !getPage("ada").Hidden {
		t.Fatalf("page not hidden")
	}
	if strings.Contains(Render(""), "@ada](") {
		t.Errorf("hidden page is listed on the home page")
	}
	if !strings.Contains(Render("ada"), "hidden by the Signpost moderator") {
		t.Errorf("hidden page should say so")
	}
	SetHidden(cross(cur), "ada", false)
	if !strings.Contains(Render(""), "@ada](") {
		t.Errorf("unhidden page missing from the home page")
	}

	old := Admin()
	SetAdmin(cross(cur), carol)
	if Admin() != carol {
		t.Errorf("admin not changed")
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	SetAdmin(cross(cur), old) // hand it back for other tests
}

func TestRender(cur realm, t *testing.T) {
	reset()
	home := Render("")
	for _, want := range []string{"# Signpost", "Claim your handle", "| 0 | 0 | 0 | 0 | 0 |"} {
		if !strings.Contains(home, want) {
			t.Errorf("empty home page is missing %q", want)
		}
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "ada", "Ada [the] *Countess*")
	SetBio(cross(cur), "Writes <b>notes</b> on engines, looms, and the poetry of numbers, one card at a time.")
	AddLink(cross(cur), "Blog", "https://ada.example")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "bob", "Bob")
	Cheer(cross(cur), "ada")
	Sign(cross(cur), "ada", "hello [x](https://evil.com)")

	page := Render("ada")
	for _, want := range []string{
		"data:image/svg+xml;base64,",        // card and buttons are drawn
		"](https://ada.example)",            // link button points at the link
		`Ada \[the\] \*Countess\*`,          // name is escaped
		`\<b\>notes\</b\>`,                  // bio is escaped
		`hello \[x\]\(https\://evil\.com\)`, // guestbook is escaped
		"[@bob](",                           // signer with a page is linked
		"func=Cheer",                        // action links
		"func=Tip",
		`exec="Sign"`,
		"1000000ugnot",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("page is missing %q", want)
		}
	}
	if strings.Contains(page, "[x](https://evil.com)") {
		t.Errorf("guestbook text became a live link")
	}

	home = Render("")
	if !strings.Contains(home, "@ada](") || !strings.Contains(home, "Most cheered") {
		t.Errorf("home page should list ada and the most cheered list")
	}
	if Render("ADA") != Render("ada") {
		t.Errorf("handles in the URL should be case-insensitive")
	}

	missing := Render("nobody")
	if !strings.Contains(missing, "Nobody has claimed **@nobody**") || !strings.Contains(missing, "func=Register") {
		t.Errorf("missing page should offer to claim the handle")
	}
	if !strings.Contains(Render("Not A Handle!"), "not a page on Signpost") {
		t.Errorf("invalid handle should not offer a claim link")
	}
	if !strings.Contains(Render("themes"), "Midnight") {
		t.Errorf("themes gallery missing")
	}
}

func TestDirectoryPaging(cur realm, t *testing.T) {
	reset()
	users := DirectoryPage + 5
	for i := 0; i < users; i++ {
		testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("signpost-test/user" + itoa(i))))
		Register(cross(cur), "user"+itoa(i), "")
	}
	first := Render("directory")
	if !strings.Contains(first, itoa(users)+" pages") || !strings.Contains(first, "Page 1 of 2") {
		t.Errorf("directory header wrong")
	}
	if !strings.Contains(first, "@user"+itoa(users-1)) || strings.Contains(first, "@user0]") {
		t.Errorf("page 1 should start with the newest pages")
	}
	second := Render("directory?p=2")
	if !strings.Contains(second, "@user0]") || !strings.Contains(second, "Newer") {
		t.Errorf("page 2 should hold the oldest pages")
	}
	if Render("directory?p=99") != Render("directory?p=2") {
		t.Errorf("out-of-range page should clamp to the last page")
	}
}

func TestTopCheered(cur realm, t *testing.T) {
	reset()
	handles := []string{"aaa", "bbb", "ccc"}
	for i, h := range handles {
		testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("signpost-test/owner" + itoa(i))))
		Register(cross(cur), h, "")
	}
	// ccc: 3 cheers, aaa: 2, bbb: 1.
	cheers := map[string]int{"aaa": 2, "bbb": 1, "ccc": 3}
	for h, n := range cheers {
		for i := 0; i < n; i++ {
			testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("signpost-test/fan" + h + itoa(i))))
			Cheer(cross(cur), h)
		}
	}
	top := topCheered(2)
	if len(top) != 2 || top[0].Handle != "ccc" || top[1].Handle != "aaa" {
		got := []string{}
		for _, p := range top {
			got = append(got, p.Handle)
		}
		t.Errorf("top cheered = %v, want [ccc aaa]", got)
	}
}
