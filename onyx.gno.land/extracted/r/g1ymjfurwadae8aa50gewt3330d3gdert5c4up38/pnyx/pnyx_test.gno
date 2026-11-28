package pnyx

import (
	"strings"
	"testing"

	"gno.land/p/nt/addrset/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
	arch     = testutils.TestAddress("archiver")
	goodHash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
)

func resetState() {
	subscribers = addrset.Set{}
	digests = nil
	nextDigestID = 0
	archiver = address(defaultArchiver)
}

func TestSubscribeUnsubscribe(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	if !Subscribe(cross(cur)) {
		t.Fatal("first Subscribe should return true")
	}
	if SubscriberCount() != 1 {
		t.Fatalf("SubscriberCount should be 1, got %d", SubscriberCount())
	}
	if !IsSubscribed(alice) {
		t.Fatal("alice should be subscribed")
	}
	if Subscribe(cross(cur)) {
		t.Fatal("second Subscribe should return false")
	}
	if SubscriberCount() != 1 {
		t.Fatalf("SubscriberCount should still be 1, got %d", SubscriberCount())
	}
	if !Unsubscribe(cross(cur)) {
		t.Fatal("Unsubscribe should return true")
	}
	if SubscriberCount() != 0 {
		t.Fatalf("SubscriberCount should be 0, got %d", SubscriberCount())
	}
	if Unsubscribe(cross(cur)) {
		t.Fatal("second Unsubscribe should return false")
	}
}

func TestSubscribeIsOwnAddressOnly(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Subscribe(cross(cur))

	testing.SetRealm(testing.NewUserRealm(bob))
	if IsSubscribed(bob) {
		t.Fatal("bob should not be subscribed")
	}
	if Unsubscribe(cross(cur)) {
		t.Fatal("bob unsubscribing should return false")
	}
	if !IsSubscribed(alice) {
		t.Fatal("alice should still be subscribed after bob unsubscribes")
	}
	if SubscriberCount() != 1 {
		t.Fatalf("SubscriberCount should be 1, got %d", SubscriberCount())
	}
}

func TestArchiveDigest(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(arch))

	id := ArchiveDigest(cross(cur), 43, "Set validators", "Short summary.", "Full digest text.", goodHash)
	if id != 0 {
		t.Fatalf("first archive id should be 0, got %d", id)
	}
	if DigestCount() != 1 {
		t.Fatalf("DigestCount should be 1, got %d", DigestCount())
	}
	d := GetDigest(0)
	if d.ProposalID != 43 || d.Title != "Set validators" || d.Summary != "Short summary." || d.Text != "Full digest text." || d.Hash != goodHash {
		t.Fatalf("stored digest does not match what was archived: %+v", d)
	}

	id = ArchiveDigest(cross(cur), 44, "Second", "S.", "T.", goodHash)
	if id != 1 {
		t.Fatalf("second archive id should be 1, got %d", id)
	}
	latest := LatestDigests(1)
	if len(latest) != 1 || latest[0].ID != 1 {
		t.Fatal("LatestDigests(1) should return the newest digest first")
	}
}

func TestArchiveDigestNonArchiverPanics(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsWithMessage(t, cur, "only the archiver can archive a digest", func() {
		ArchiveDigest(cross(cur), 43, "Title", "Summary.", "Text.", goodHash)
	})
	if DigestCount() != 0 {
		t.Fatal("failed archive must not store a digest")
	}
}

func TestArchiveDigestBadInputPanics(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(arch))
	urequire.AbortsWithMessage(t, cur, "hash must be a 64 character SHA-256 hex digest", func() {
		ArchiveDigest(cross(cur), 43, "Title", "Summary.", "Text.", "tooshort")
	})
	urequire.AbortsWithMessage(t, cur, "proposal id must be positive", func() {
		ArchiveDigest(cross(cur), -1, "Title", "Summary.", "Text.", goodHash)
	})
	urequire.AbortsWithMessage(t, cur, "title must not be empty", func() {
		ArchiveDigest(cross(cur), 43, "", "Summary.", "Text.", goodHash)
	})
	urequire.AbortsWithMessage(t, cur, "digest text must not be empty", func() {
		ArchiveDigest(cross(cur), 43, "Title", "Summary.", "", goodHash)
	})
}

func TestSetArchiver(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(arch))
	SetArchiver(cross(cur), bob)
	if Archiver() != bob {
		t.Fatal("archiver should now be bob")
	}

	testing.SetRealm(testing.NewUserRealm(arch))
	urequire.AbortsWithMessage(t, cur, "only the archiver can archive a digest", func() {
		ArchiveDigest(cross(cur), 43, "Title", "Summary.", "Text.", goodHash)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	ArchiveDigest(cross(cur), 43, "Title", "Summary.", "Text.", goodHash)
	if DigestCount() != 1 {
		t.Fatal("bob should be able to archive after the handover")
	}
}

func TestSetArchiverNonArchiverPanics(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsWithMessage(t, cur, "only the archiver can hand over the archiver role", func() {
		SetArchiver(cross(cur), bob)
	})
	if Archiver() != arch {
		t.Fatal("archiver should be unchanged after a failed handover")
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	archiver = arch
	testing.SetRealm(testing.NewUserRealm(alice))
	Subscribe(cross(cur))
	testing.SetRealm(testing.NewUserRealm(arch))
	ArchiveDigest(cross(cur), 43, "Set validators", "Short summary.", "Full digest text.", goodHash)

	home := Render("")
	if !strings.Contains(home, "Pnyx") {
		t.Fatal("home render should carry the title")
	}
	if !strings.Contains(home, "Subscribers: 1") {
		t.Fatal("home render should show the subscriber count")
	}
	if !strings.Contains(home, "Set validators") {
		t.Fatal("home render should list the archived digest")
	}

	one := Render("digests/0")
	if !strings.Contains(one, "Prop #43") || !strings.Contains(one, "Full digest text.") {
		t.Fatal("digest render should show the proposal and the text")
	}
	if !strings.Contains(one, goodHash) {
		t.Fatal("digest render should show the hash")
	}

	missing := Render("digests/99")
	if !strings.Contains(missing, "Not found") {
		t.Fatal("unknown digest id should render Not found")
	}

	// Attacker-controlled path segments must never come back raw.
	nasty := Render("digests/<script>alert(1)</script>")
	if strings.Contains(nasty, "<script>") {
		t.Fatal("render must not echo raw markup from the path")
	}
	nasty = Render("<img src=x onerror=alert(1)>")
	if strings.Contains(nasty, "<img") {
		t.Fatal("render must not echo raw markup from an unknown path")
	}
}

func TestRenderEmpty(t *testing.T) {
	resetState()
	home := Render("")
	if !strings.Contains(home, "No digests archived yet") {
		t.Fatal("empty home render should say no digests are archived yet")
	}
	list := Render("digests")
	if !strings.Contains(list, "No digests archived yet") {
		t.Fatal("empty digest list should say no digests are archived yet")
	}
}
