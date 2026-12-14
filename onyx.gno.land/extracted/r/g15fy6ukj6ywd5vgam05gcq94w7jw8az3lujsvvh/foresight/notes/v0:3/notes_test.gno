package notes

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/moul/addrset/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	alice = address("g12cs4cehujpffpjpywmkqj43m6u5ya53nj69sjz")
	bob   = address("g1jvh5ukk07dvd57fxefcp5aa29xaydxmxs7myyp")
	carol = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	dig1  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	dig2  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	fork1 = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
)

// Tests share package state, so every test starts from a fresh realm with
// alice as admin.
func reset() {
	series = nil
	seriesIndex = map[string]int{}
	byProposal = map[int64][]int{}
	proposalSeen = map[int64]bool{}
	proposals = nil
	recent = nil
	posters = addrset.Set{}
	admin = ownable.NewWithAddress(alice)
}

func publish(cur realm, proposal int64, body, digest string) (int, int) {
	return Publish(cur, proposal, "Note for "+strconv.FormatInt(proposal, 10), "gnoland-1", 1900000, fork1, "succeeds", "high: Changes the validator set\n", body, digest)
}

func TestAllowlistGatesPublishing(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	// alice is the admin and can publish without being on the list.
	if id, v := publish(cross(cur), 7, "admin note", dig1); id != 1 || v != 1 {
		t.Fatalf("admin publish: id %d v %d", id, v)
	}

	// bob is not allowed yet.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "allowlist", func() {
		publish(cross(cur), 7, "bob note", dig2)
	})

	// Only the admin edits the list.
	uassert.AbortsContains(t, cur, "not owner", func() {
		AdminAddPoster(cross(cur), bob)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), bob)
	uassert.Equal(t, 1, PosterCount())
	uassert.Equal(t, bob.String(), Posters()[0].String())

	testing.SetRealm(testing.NewUserRealm(bob))
	id, v := publish(cross(cur), 7, "bob note", dig1)
	if id != 2 || v != 1 {
		t.Fatalf("bob publish: id %d v %d", id, v)
	}

	// Removing a poster stops future versions; it does not delete history.
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminRemovePoster(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "allowlist", func() {
		publish(cross(cur), 7, "bob again", dig1)
	})
	if _, ok := Get(2, 1); !ok {
		t.Fatal("removing a poster must keep their notes")
	}
}

func TestVersionsKeepHistory(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	id1, v1 := publish(cross(cur), 7, "first body", dig1)
	id2, v2 := publish(cross(cur), 7, "second body", dig2)
	if id1 != 1 || id2 != 1 || v1 != 1 || v2 != 2 {
		t.Fatalf("series %d/%d versions %d/%d", id1, id2, v1, v2)
	}
	uassert.Equal(t, 2, Versions(1))
	uassert.Equal(t, 2, NoteCount())
	uassert.Equal(t, 1, ProposalCount())

	old, ok := Get(1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, "first body", old.Body)
	uassert.Equal(t, dig1, old.Digest)
	latest, ok := Get(1, 0)
	uassert.True(t, ok)
	uassert.Equal(t, "second body", latest.Body)

	// A re-run never overwrites: both versions stay addressable and the old
	// one says it is superseded.
	uassert.True(t, strings.Contains(Render("note/1/1"), "first body"))
	uassert.True(t, strings.Contains(Render("note/1/1"), "Superseded by [v2]"))
	uassert.True(t, strings.Contains(Render("note/1"), "second body"))
	uassert.True(t, strings.Contains(Render("note/1"), "Latest of 2 versions"))
	uassert.True(t, strings.Contains(Render("proposal/7"), "[v1]"))
	uassert.True(t, strings.Contains(Render("proposal/7"), "[v2]"))
	// The home list shows both versions, newest first.
	home := Render("")
	uassert.True(t, strings.Contains(home, "[v2]("))
	uassert.True(t, strings.Contains(home, "[v1]("))
}

func TestAgreementAcrossPublishers(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), bob)
	AdminAddPoster(cross(cur), carol)

	publish(cross(cur), 12, "alice body", dig1)
	testing.SetRealm(testing.NewUserRealm(bob))
	publish(cross(cur), 12, "bob body", dig1)
	notes, results := Agreement(12)
	uassert.Equal(t, 2, notes)
	uassert.Equal(t, 1, results)
	page := Render("proposal/12")
	uassert.True(t, strings.Contains(page, "agree"))
	uassert.True(t, strings.Contains(page, "alice body") == false)

	testing.SetRealm(testing.NewUserRealm(carol))
	publish(cross(cur), 12, "carol body", dig2)
	notes, results = Agreement(12)
	uassert.Equal(t, 3, notes)
	uassert.Equal(t, 2, results)
	uassert.True(t, strings.Contains(Render("proposal/12"), "different results"))
	uassert.Equal(t, 3, len(ForProposal(12)))

	// A publisher's later version replaces their entry in agreement.
	testing.SetRealm(testing.NewUserRealm(carol))
	publish(cross(cur), 12, "carol re-run", dig1)
	notes, results = Agreement(12)
	uassert.Equal(t, 3, notes)
	uassert.Equal(t, 1, results)
}

func TestAdminTransfer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Error(t, AdminTransfer(cross(cur), bob))

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.NoError(t, AdminTransfer(cross(cur), bob))
	uassert.Equal(t, bob.String(), Admin().String())

	// alice lost the keys to the allowlist.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not owner", func() {
		AdminAddPoster(cross(cur), carol)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	AdminAddPoster(cross(cur), carol)
	uassert.Equal(t, 1, PosterCount())
}

func TestLimits(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	const ok = "body"

	uassert.AbortsContains(t, cur, "proposal", func() {
		Publish(cross(cur), 0, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "title", func() {
		Publish(cross(cur), 1, "", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "title", func() {
		Publish(cross(cur), 1, strings.Repeat("t", MaxTitle+1), "gnoland-1", 1, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "network", func() {
		Publish(cross(cur), 1, "t", "", 1, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "network", func() {
		Publish(cross(cur), 1, "t", "gnoland 1", 1, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "simHeight", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 0, fork1, "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "forkDigest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, "short", "succeeds", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "digest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig2[:63])
	})
	uassert.AbortsContains(t, cur, "digest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, strings.ToUpper(dig2))
	})
	uassert.AbortsContains(t, cur, "body", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", "", dig1)
	})
	uassert.AbortsContains(t, cur, "body", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", strings.Repeat("b", MaxBody+1), dig1)
	})
	uassert.AbortsContains(t, cur, "verdict", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "maybe", "", ok, dig1)
	})
	uassert.AbortsContains(t, cur, "flag", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", strings.Repeat("f", MaxFlagLen+1), ok, dig1)
	})
	many := ""
	for i := 0; i < MaxFlags+1; i++ {
		many += "flag\n"
	}
	uassert.AbortsContains(t, cur, "flags", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", many, ok, dig1)
	})

	// The version cap bounds one publisher's history per proposal.
	for i := 0; i < MaxVersions; i++ {
		publish(cross(cur), 2, ok, dig1)
	}
	uassert.AbortsContains(t, cur, "versions", func() {
		publish(cross(cur), 2, ok, dig1)
	})
}

func TestRenderPathsAndEscaping(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), bob)
	Publish(cross(cur), 3, "Set | Mithrandir [60]", "gnoland-1", 10, fork1, "fails", "high: a|b\n", "**FAILS** at height 10", dig1)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Set \\| Mithrandir \\[60\\]"))
	uassert.True(t, strings.Contains(home, "Foresight notes"))
	uassert.True(t, strings.Contains(Render("note/1/1"), "**FAILS** at height 10"))
	uassert.True(t, strings.Contains(Render("note/1/1"), "❌ fails"))
	uassert.True(t, strings.Contains(Render("note/1/1"), self+":note/1/1"))

	// A body that repeats "Foresight: <title>" as an H1 loses that line: the
	// page title already says it.
	testing.SetRealm(testing.NewUserRealm(alice))
	publish(cross(cur), 4, "# Foresight: Report title\n\nResult: succeeds\n", dig2)
	full := Render("note/2/1")
	uassert.True(t, strings.Contains(full, "# Foresight note #2 v1 — Note for 4"))
	uassert.True(t, strings.Contains(full, "# Foresight: Report title") == false)
	uassert.True(t, strings.Contains(full, "Result: succeeds"))

	posters := Render("posters")
	uassert.True(t, strings.Contains(posters, "Poster allowlist"))
	uassert.True(t, strings.Contains(posters, bob.String()))

	for _, p := range []string{"proposal/999", "note/1/9", "note/0", "note/1/1/1", "nope/1", "proposal/x"} {
		if got := Render(p); !strings.Contains(got, "Not found") {
			t.Fatalf("%s: %q", p, got)
		}
	}
	uassert.True(t, strings.Contains(Render("proposal/3"), "Canonical link"))

	// Trailing slash is the same page.
	uassert.Equal(t, Render("proposal/3"), Render("proposal/3/"))
}

func TestPostersSorted(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), carol)
	AdminAddPoster(cross(cur), bob)
	AdminAddPoster(cross(cur), alice) // admin may also be listed; it changes nothing
	list := Posters()
	uassert.Equal(t, 3, len(list))
	for i := 1; i < len(list); i++ {
		if list[i-1].String() > list[i].String() {
			t.Fatalf("posters not sorted: %v", list)
		}
	}
	AdminRemovePoster(cross(cur), bob)
	uassert.Equal(t, 2, PosterCount())
}
