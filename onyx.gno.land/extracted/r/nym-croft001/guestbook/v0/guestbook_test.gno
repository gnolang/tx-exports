package guestbook

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v0"
)

func resetBooks() {
	books = avl.Tree{}
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

// TestGuestbookButtonForgeryEscaped covers Blueprint §8.1 T3.
func TestGuestbookButtonForgeryEscaped(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-owner")
	attacker := testutils.TestAddress("gb-attacker")

	testing.SetRealm(testing.NewUserRealm(attacker))
	forged := `Nice page! <gno-button href="/r/evil$help&func=Drain" label="Tip 10 GNOT" /> [click](/r/evil$help&func=Steal)`
	Sign(cross(cur), owner, forged)

	out := Widget().Render(croftkit.RenderCtx{Owner: owner})
	// The legitimate Sign button is allowed; the attacker's forged button and $help link must NOT appear.
	if strings.Contains(out, "Drain") && strings.Contains(out, `<gno-button href="/r/evil`) {
		t.Fatalf("forged <gno-button> survived in guestbook render:\n%s", out)
	}
	if strings.Contains(out, "/r/evil$help") {
		t.Fatalf("forged $help txlink survived in guestbook render:\n%s", out)
	}
	if !strings.Contains(out, "✍️ Sign the guestbook") {
		t.Fatalf("legitimate Sign button missing:\n%s", out)
	}
}

// TestSignRateLimited covers Blueprint §8.1 T8.
func TestSignRateLimited(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-rate-owner")
	visitor := testutils.TestAddress("gb-rate-visitor")

	testing.SetHeight(1000)
	testing.SetRealm(testing.NewUserRealm(visitor))
	Sign(cross(cur), owner, "First visit!")

	// Second sign immediately must abort.
	assertAborts(t, "immediate second sign", func() {
		Sign(cross(cur), owner, "Spam!")
	})

	// Still rate-limited 1 block before window ends.
	testing.SetHeight(1000 + RateLimitBlocks - 1)
	testing.SetRealm(testing.NewUserRealm(visitor))
	assertAborts(t, "sign 1 block too early", func() {
		Sign(cross(cur), owner, "Still too early")
	})

	// Allowed once RateLimitBlocks have elapsed.
	testing.SetHeight(1000 + RateLimitBlocks)
	testing.SetRealm(testing.NewUserRealm(visitor))
	Sign(cross(cur), owner, "Back tomorrow!")
	if EntryCount(owner) != 2 {
		t.Fatalf("expected 2 entries, got %d", EntryCount(owner))
	}
}

// TestHideKeepsEntry covers Blueprint §8.1 T10 (owner Hide must not delete or steal deposit).
func TestHideKeepsEntry(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-hide-owner")
	visitor := testutils.TestAddress("gb-hide-visitor")

	testing.SetHeight(2000)
	testing.SetRealm(testing.NewUserRealm(visitor))
	Sign(cross(cur), owner, "Hello world")

	// Owner hides entry #1.
	testing.SetRealm(testing.NewUserRealm(owner))
	Hide(cross(cur), 1, true)

	// Entry must still be stored (deposit not taken), but hidden from Render.
	if EntryCount(owner) != 1 {
		t.Fatalf("Hide must not delete entry; got count=%d", EntryCount(owner))
	}
	out := Widget().Render(croftkit.RenderCtx{Owner: owner})
	if strings.Contains(out, "Hello world") {
		t.Fatalf("hidden entry still visible in render:\n%s", out)
	}

	// Unhiding restores visibility.
	Hide(cross(cur), 1, false)
	out = Widget().Render(croftkit.RenderCtx{Owner: owner})
	if !strings.Contains(out, "Hello world") {
		t.Fatalf("unhidden entry not visible in render:\n%s", out)
	}
}

// TestPurgeDelay covers Blueprint §8.1 T10 (Purge only after PurgeDelayBlocks).
func TestPurgeDelay(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-purge-owner")
	visitor := testutils.TestAddress("gb-purge-visitor")

	testing.SetHeight(5000)
	testing.SetRealm(testing.NewUserRealm(visitor))
	Sign(cross(cur), owner, "Old spam")

	// Cannot purge while visible.
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAborts(t, "purge visible entry", func() {
		Purge(cross(cur), 1)
	})

	// Hide at height 5000.
	Hide(cross(cur), 1, true)

	// Cannot purge before delay elapses.
	testing.SetHeight(5000 + PurgeDelayBlocks - 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAborts(t, "purge before delay", func() {
		Purge(cross(cur), 1)
	})

	// Purge succeeds once delay elapses.
	testing.SetHeight(5000 + PurgeDelayBlocks)
	testing.SetRealm(testing.NewUserRealm(owner))
	Purge(cross(cur), 1)
	if EntryCount(owner) != 0 {
		t.Fatalf("expected 0 entries after Purge, got %d", EntryCount(owner))
	}
}

func TestRetractAndAccessControls(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-acl-owner")
	visitor := testutils.TestAddress("gb-acl-visitor")
	other := testutils.TestAddress("gb-acl-other")

	// Owner cannot sign own guestbook.
	testing.SetRealm(testing.NewUserRealm(owner))
	assertAborts(t, "owner self-sign", func() {
		Sign(cross(cur), owner, "Self praise")
	})

	// Realm caller rejected (T2).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/v0"))
	assertAborts(t, "realm Sign", func() {
		Sign(cross(cur), owner, "Bot")
	})

	// Visitor signs, other cannot retract, visitor CAN retract.
	testing.SetRealm(testing.NewUserRealm(visitor))
	Sign(cross(cur), owner, "Legit entry")

	testing.SetRealm(testing.NewUserRealm(other))
	assertAborts(t, "stranger Retract", func() {
		Retract(cross(cur), owner, 1)
	})

	testing.SetRealm(testing.NewUserRealm(visitor))
	Retract(cross(cur), owner, 1)
	if EntryCount(owner) != 0 {
		t.Fatalf("expected 0 entries after Retract, got %d", EntryCount(owner))
	}
}

func TestGuestbookPageScopedIsolation(cur realm, t *testing.T) {
	resetBooks()
	owner := testutils.TestAddress("gb-scope-owner")
	visitor := testutils.TestAddress("gb-scope-visitor")

	testing.SetRealm(testing.NewUserRealm(visitor))
	SignPage(cross(cur), owner, "alice/meetup", "See you Friday!")
	SignPage(cross(cur), owner, "alice/project", "Nice launch!")

	if EntryCountPage(owner, "alice/meetup") != 1 || EntryCountPage(owner, "alice/project") != 1 {
		t.Fatalf("expected 1 entry per scoped page")
	}
	if EntryCount(owner) != 0 {
		t.Fatalf("expected default page to remain empty, got %d", EntryCount(owner))
	}

	meetupOut := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "alice/meetup"})
	if !strings.Contains(meetupOut, "See you Friday!") || strings.Contains(meetupOut, "Nice launch!") {
		t.Fatalf("meetup guestbook leaked or missed entries:\n%s", meetupOut)
	}
	if !strings.Contains(meetupOut, "SignPage") {
		t.Fatalf("expected SignPage txlink for scoped guestbook:\n%s", meetupOut)
	}

	// Owner hides on meetup only; project unaffected.
	testing.SetRealm(testing.NewUserRealm(owner))
	HidePage(cross(cur), "alice/meetup", 1, true)
	projOut := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "alice/project"})
	if !strings.Contains(projOut, "Nice launch!") {
		t.Fatalf("hiding meetup entry affected project page:\n%s", projOut)
	}
}
