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
	dave  = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	eve   = address("g1aqtk8yktstknfxzu8j94sg7msxt4jsedxjquul")

	dig1  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	dig2  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	dig3  = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
	dig4  = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
	dig5  = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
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
	attestations = map[int64][]Attestation{}
	attestIndex = map[string]int{}
	lookupDAOProposal = defaultLookupDAOProposal
}

func encodePage(key, before, after string) string {
	return key + "\n" + strconv.Itoa(len(before)) + " " + strconv.Itoa(len(after)) + "\n" + before + after
}

func publish(cur realm, proposal int64, body, digest string) (int, int) {
	return Publish(cur, proposal, "Note for "+strconv.FormatInt(proposal, 10), "gnoland-1", 1900000, fork1, "succeeds", "high: Changes the validator set\n", body, digest, "")
}

func publishWithPages(cur realm, proposal int64, body, digest, pages string) (int, int) {
	return Publish(cur, proposal, "Note for "+strconv.FormatInt(proposal, 10), "gnoland-1", 1900000, fork1, "succeeds", "high: Changes the validator set\n", body, digest, pages)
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
	page = Render("proposal/12")
	uassert.True(t, strings.Contains(page, "different results"))
	uassert.True(t, strings.Contains(page, self+":compare/12"))
	uassert.Equal(t, 3, len(ForProposal(12)))

	// A publisher's later version replaces their entry in agreement.
	testing.SetRealm(testing.NewUserRealm(carol))
	publish(cross(cur), 12, "carol re-run", dig1)
	notes, results = Agreement(12)
	uassert.Equal(t, 3, notes)
	uassert.Equal(t, 1, results)
}

func TestOnchainPageDiffRendering(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	pages := encodePage(
		"gno.land/r/sys/validators/v0:",
		"- #4: g1d8yk4e (20)\n- #5: g1moul (60)\n- #6: g1m8g9l5 (20)\n",
		"- #4: g1d8yk4e (20)\n- #5: g1moul (1)\n- #6: g1m8g9l5 (20)\n",
	) + encodePage(
		"gno.land/r/demo/new:",
		"",
		"# Brand new realm\n",
	) + encodePage(
		"gno.land/r/demo/gone:",
		"old content\n",
		"",
	)

	id, v := publishWithPages(cross(cur), 31, "Summary body without diffs.", dig1, pages)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, v)

	// Get returns a defensive copy of Pages.
	got, ok := Get(1, 1)
	uassert.True(t, ok)
	uassert.Equal(t, 3, len(got.Pages))
	got.Pages[0].Key = "mutated"
	got2, _ := Get(1, 1)
	uassert.Equal(t, "gno.land/r/sys/validators/v0:", got2.Pages[0].Key)

	// Both proposal/<id> and note/<id>/<v> render the on-chain pagediff output.
	for _, route := range []string{"proposal/31", "note/1/1"} {
		rendered := Render(route)
		uassert.True(t, strings.Contains(rendered, "Page diffs (computed on chain)"))
		uassert.True(t, strings.Contains(rendered, "### gno.land/r/sys/validators/v0: (changed, +1 −1)"))
		uassert.True(t, strings.Contains(rendered, "```diff\n"))
		uassert.True(t, strings.Contains(rendered, "- - #5: g1moul (60)\n"))
		uassert.True(t, strings.Contains(rendered, "+ - #5: g1moul (1)\n"))
		uassert.True(t, strings.Contains(rendered, "### gno.land/r/demo/new: (appeared, +1 −0)"))
		uassert.True(t, strings.Contains(rendered, "### gno.land/r/demo/gone: (disappeared, +0 −1)"))
	}

	// Code fences inside page text cannot break out of the rendered diff block.
	fencePages := encodePage("gno.land/r/evil:", "before\n", "```\n# injected\n```\n")
	publishWithPages(cross(cur), 32, "Evil page summary", dig2, fencePages)
	evilPage := Render("proposal/32")
	uassert.True(t, strings.Contains(evilPage, "```\n# injected") == false)
	uassert.True(t, strings.Contains(evilPage, "` ` `"))
}

func TestComparePage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), bob)
	AdminAddPoster(cross(cur), carol)
	AdminAddPoster(cross(cur), dave)
	AdminAddPoster(cross(cur), eve)

	// Unknown proposal.
	uassert.True(t, strings.Contains(Render("compare/999"), "Not found"))

	// Single publisher: cannot compare yet.
	pagesA := encodePage("chain:validators", "g1moul power 60\n", "g1moul power 1\n")
	publishWithPages(cross(cur), 31, "**Result: succeeds**\n- Balances changed: 0\n", dig1, pagesA)
	one := Render("compare/31")
	uassert.True(t, strings.Contains(one, "Compare proposal #31"))
	uassert.True(t, strings.Contains(one, "at least 2 publishers"))

	// Second publisher agrees.
	testing.SetRealm(testing.NewUserRealm(bob))
	publishWithPages(cross(cur), 31, "**Result: succeeds**\n- Balances changed: 0\n", dig1, pagesA)
	agree := Render("compare/31")
	uassert.True(t, strings.Contains(agree, "All 2 publishers agree"))

	// Second publisher re-runs with a disagreeing body and page diff.
	pagesB := encodePage("chain:validators", "g1moul power 60\n", "g1moul power 10\n")
	publishWithPages(cross(cur), 31, "**Result: FAILS**\n- Balances changed: 1\n", dig2, pagesB)
	diffPage := Render("compare/31")
	uassert.True(t, strings.Contains(diffPage, "2 distinct report digests"))
	uassert.True(t, strings.Contains(diffPage, "Body diff"))
	uassert.True(t, strings.Contains(diffPage, "- **Result: succeeds**"))
	uassert.True(t, strings.Contains(diffPage, "+ **Result: FAILS**"))
	uassert.True(t, strings.Contains(diffPage, "Page diffs comparison"))
	uassert.True(t, strings.Contains(diffPage, "power 10"))

	// Note page also links to compare when publishers disagree.
	uassert.True(t, strings.Contains(Render("note/1/1"), self+":compare/31"))

	// Trailing slash on compare/<id> works identically.
	uassert.Equal(t, diffPage, Render("compare/31/"))

	// Pair cap and proposal render cap bound work when many publishers disagree.
	testing.SetRealm(testing.NewUserRealm(carol))
	publish(cross(cur), 31, "carol body", dig3)
	testing.SetRealm(testing.NewUserRealm(dave))
	publish(cross(cur), 31, "dave body", dig4)
	testing.SetRealm(testing.NewUserRealm(eve))
	publish(cross(cur), 31, "eve body", dig5)
	// 5 publishers with 5 distinct digests => 10 pairs (> maxComparePairs=6) and 5 results (> maxDiffRender=4).
	five := Render("compare/31")
	uassert.True(t, strings.Contains(five, "Showing first 6 disagreeing pairs"))
	propFive := Render("proposal/31")
	uassert.True(t, strings.Contains(propFive, "Showing first 4 distinct results"))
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
		Publish(cross(cur), 0, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "title", func() {
		Publish(cross(cur), 1, "", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "title", func() {
		Publish(cross(cur), 1, strings.Repeat("t", MaxTitle+1), "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "network", func() {
		Publish(cross(cur), 1, "t", "", 1, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "network", func() {
		Publish(cross(cur), 1, "t", "gnoland 1", 1, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "simHeight", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 0, fork1, "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "forkDigest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, "short", "succeeds", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "digest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig2[:63], "")
	})
	uassert.AbortsContains(t, cur, "digest", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, strings.ToUpper(dig2), "")
	})
	uassert.AbortsContains(t, cur, "body", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", "", dig1, "")
	})
	uassert.AbortsContains(t, cur, "body", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", strings.Repeat("b", MaxBody+1), dig1, "")
	})
	uassert.AbortsContains(t, cur, "verdict", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "maybe", "", ok, dig1, "")
	})
	uassert.AbortsContains(t, cur, "flag", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", strings.Repeat("f", MaxFlagLen+1), ok, dig1, "")
	})
	many := ""
	for i := 0; i < MaxFlags+1; i++ {
		many += "flag\n"
	}
	uassert.AbortsContains(t, cur, "flags", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", many, ok, dig1, "")
	})

	// Page payload validation and caps.
	uassert.AbortsContains(t, cur, "malformed", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "no-newline")
	})
	uassert.AbortsContains(t, cur, "page key", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, encodePage("", "a", "b"))
	})
	uassert.AbortsContains(t, cur, "page key", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, encodePage(strings.Repeat("k", MaxPageKey+1), "a", "b"))
	})
	uassert.AbortsContains(t, cur, "duplicate", func() {
		dup := encodePage("p:", "a", "b") + encodePage("p:", "c", "d")
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, dup)
	})
	uassert.AbortsContains(t, cur, "identical", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, encodePage("p:", "same", "same"))
	})
	uassert.AbortsContains(t, cur, "truncated", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "p:\n10 10\nabc")
	})
	uassert.AbortsContains(t, cur, "invalid page lengths", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, "p:\n-1 1\na")
	})
	uassert.AbortsContains(t, cur, "page text", func() {
		big := strings.Repeat("x", MaxPageText+1)
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, encodePage("p:", "a", big))
	})
	uassert.AbortsContains(t, cur, "lines", func() {
		manyLines := strings.Repeat("x\n", MaxPageLines+1)
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, encodePage("p:", "a\n", manyLines))
	})
	tooManyPages := ""
	for i := 0; i < MaxPages+1; i++ {
		tooManyPages += encodePage("p/"+strconv.Itoa(i), "a", "b")
	}
	uassert.AbortsContains(t, cur, "pages", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, tooManyPages)
	})
	uassert.AbortsContains(t, cur, "pages over", func() {
		Publish(cross(cur), 1, "t", "gnoland-1", 1, fork1, "succeeds", "", ok, dig1, strings.Repeat("x", MaxPagesBytes+1))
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
	Publish(cross(cur), 3, "Set | Mithrandir [60]", "gnoland-1", 10, fork1, "fails", "high: a|b\n", "**FAILS** at height 10", dig1, "")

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

	for _, p := range []string{"proposal/999", "compare/999", "compare/x", "note/1/9", "note/0", "note/1/0", "note/1/1/1", "nope/1", "proposal/x"} {
		if got := Render(p); !strings.Contains(got, "Not found") {
			t.Fatalf("%s: %q", p, got)
		}
	}
	uassert.True(t, strings.Contains(Render("proposal/3"), "Canonical link"))

	// Trailing slash is the same page.
	uassert.Equal(t, Render("proposal/3"), Render("proposal/3/"))
}

func stubDAO(props map[int64]DAOProposal) {
	lookupDAOProposal = func(id int64) DAOProposal {
		if p, ok := props[id]; ok {
			p.Exists = true
			return p
		}
		return DAOProposal{}
	}
}

// has and hasNot are compact substring assertions for rendered pages.
func has(t *testing.T, page string, subs ...string) {
	for _, s := range subs {
		if !strings.Contains(page, s) {
			t.Fatalf("missing %q in:\n%s", s, page)
		}
	}
}

func hasNot(t *testing.T, page string, subs ...string) {
	for _, s := range subs {
		if strings.Contains(page, s) {
			t.Fatalf("unexpected %q in:\n%s", s, page)
		}
	}
}

func eqi(t *testing.T, want, got int) {
	if want != got {
		t.Fatalf("want %d got %d", want, got)
	}
}

func eqs(t *testing.T, want, got string) {
	if want != got {
		t.Fatalf("want %q got %q", want, got)
	}
}

func TestOnchainExecutorRisk(cur realm, t *testing.T) {
	reset()
	for _, p := range []string{
		"gno.land/r/sys/params", "gno.land/r/sys/params:v1",
		"gno.land/r/sys/validators", "gno.land/r/sys/validators/v0", "gno.land/r/sys/validators/v2",
		"gno.land/r/gov/dao/impl", "gno.land/r/gov/dao/impl/v0", "gno.land/r/gov/dao/memberstore",
		"gno.land/r/gov/dao/memberstore/v0", "gno.land/r/gov/dao/treasury", "gno.land/r/gov/dao/treasury/v0",
		"gno.land/r/sys/names", "gno.land/r/sys/names/v0", "gno.land/r/sys/users", "gno.land/r/sys/users/v1",
	} {
		if sev, why := onchainExecutorRisk(p); sev != RiskHigh || why == "" {
			t.Fatalf("%s: got %q %q, want HIGH", p, sev, why)
		}
	}
	if sev, why := onchainExecutorRisk("gno.land/r/demo/evil"); sev != RiskMed || why == "" {
		t.Fatalf("third-party realm: got %q %q, want MED", sev, why)
	}
	for _, p := range []string{"", "   ", "gno.land/r/gov/dao", "gno.land/r/sys/other"} {
		if sev, why := onchainExecutorRisk(p); sev != "" || why != "" {
			t.Fatalf("%q: got %q %q, want no flag", p, sev, why)
		}
	}
}

func TestLiveGovDAOProposals(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	// No DAO: no live section. Live #0 (HIGH risk), gap at #1, #2 audited;
	// the #3/#4 double miss stops the scan.
	hasNot(t, Render(""), "Live GovDAO proposals")
	has(t, Render("proposal/5"), "Not found")
	stubDAO(map[int64]DAOProposal{
		0: {Title: "Upgrade params", Author: bob, ExecutorRealm: "gno.land/r/sys/params"},
		2: {Title: "Treasury grant", Author: carol, ExecutorRealm: "gno.land/r/gov/dao/treasury"},
		5: {Title: "Hidden behind gap", Author: dave, ExecutorRealm: "gno.land/r/demo/party"},
	})
	publish(cross(cur), 2, "**Result: succeeds**", dig1)

	home := Render("")
	has(t, home, "Live GovDAO proposals", "| Proposal | Executor | Audit | Flags | Verifiers |",
		"[#0 Upgrade params]("+self+":proposal/0)", "🔴 HIGH risk", "✅ succeeds")
	hasNot(t, home, "Hidden behind gap", self+":proposal/5")
	if strings.Index(home, "Live GovDAO proposals") > strings.Index(home, "Recent versions") ||
		strings.Index(home, "proposal/2") > strings.Index(home, "proposal/0") {
		t.Fatal("live section must be above recent versions, newest first")
	}

	// Unaudited live page renders from on-chain data alone.
	live := Render("proposal/0")
	has(t, live, "# Proposal #0", "Upgrade params", "[← All notes]("+self+")",
		"· [View on GovDAO](/r/gov/dao:0)", "## Red flags", "🔴 HIGH risk", "gno.land/r/sys/params",
		"## On-chain metadata", "/u/"+bob.String(), "## Vote on GovDAO", "No Foresight note has audited",
		"[Vote YES](/r/gov/dao$help&func=MustVoteOnProposalSimple&pid=0&option=YES)",
		"[Vote NO](/r/gov/dao$help&func=MustVoteOnProposalSimple&pid=0&option=NO)",
		"[Vote ABSTAIN](/r/gov/dao$help&func=MustVoteOnProposalSimple&pid=0&option=ABSTAIN)")
	hasNot(t, live, "Not found", "Independent verifications")

	audited := Render("proposal/2")
	has(t, audited, "Treasury grant", "## Red flags", "🔴 HIGH risk",
		"high: Changes the validator set", "/r/gov/dao:2", "## Independent verifications",
		"## Page diffs (computed on chain)")
	eqs(t, audited, Render("proposal/2/"))

	stubDAO(map[int64]DAOProposal{0: {Title: "Party", Author: dave, ExecutorRealm: "gno.land/r/demo/party"}})
	has(t, Render("proposal/0"), "🟠 MED risk", "third-party executor realm")
}

func TestAttest(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	publish(cross(cur), 7, "alice body", dig1)

	// eve is off the allowlist and still may attest.
	testing.SetRealm(testing.NewUserRealm(eve))
	Attest(cross(cur), 7, fork1, dig1)
	eqi(t, 1, AttesterCount(7))
	eqi(t, 1, AttestationCount(7, dig1))
	eqi(t, 0, AttestationCount(7, dig2))
	all := Attestations(7)
	eqi(t, 1, len(all))
	eqs(t, eve.String()+" "+fork1+" "+dig1, all[0].Attester.String()+" "+all[0].ForkDigest+" "+all[0].Digest)

	all[0].Digest = dig5
	eqs(t, dig1, Attestations(7)[0].Digest) // defensive copy

	// Stranger disagrees; eve re-attests in place.
	testing.SetRealm(testing.NewUserRealm(dave))
	Attest(cross(cur), 7, fork1, dig2)
	testing.SetRealm(testing.NewUserRealm(eve))
	Attest(cross(cur), 7, fork1, dig2)
	eqi(t, 2, AttesterCount(7))
	eqi(t, 0, AttestationCount(7, dig1))
	eqi(t, 2, AttestationCount(7, dig2))
	all = Attestations(7)
	eqs(t, eve.String()+" "+dig2, all[0].Attester.String()+" "+all[0].Digest)

	// A publisher may attest too; counts stay separate.
	testing.SetRealm(testing.NewUserRealm(alice))
	Attest(cross(cur), 7, fork1, dig1)
	eqi(t, 3, AttesterCount(7))
	eqi(t, 1, AttestationCount(7, dig1))
	n, _ := Agreement(7)
	eqi(t, 1, n)

	// Newest note is dig1: 1 matches, 2 disagree.
	has(t, Render("proposal/7"), "## Independent verifications", "1 publisher",
		"**1** independent attester(s) reproduce it, **2** disagree",
		"[Attest this digest]("+self+"$help&func=Attest&proposal=7&forkDigest="+fork1+"&digest="+dig1+")",
		addrLink(eve), "✅ matches", "❌ differs")

	uassert.AbortsContains(t, cur, "proposal", func() { Attest(cross(cur), 0, fork1, dig2) })
	uassert.AbortsContains(t, cur, "no notes", func() { Attest(cross(cur), 8, fork1, dig2) })
	uassert.AbortsContains(t, cur, "forkDigest", func() { Attest(cross(cur), 7, "short", dig2) })
	uassert.AbortsContains(t, cur, "digest", func() { Attest(cross(cur), 7, fork1, strings.ToUpper(dig2)) })

	full := make([]Attestation, MaxAttestersPerProposal)
	for i := range full {
		full[i] = Attestation{Proposal: 7, Attester: alice, ForkDigest: fork1, Digest: dig1}
	}
	attestations[7] = full
	attestIndex = map[string]int{"7:" + alice.String(): 0}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "attesters", func() { Attest(cross(cur), 7, fork1, dig1) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Attest(cross(cur), 7, fork1, dig2)
	eqi(t, MaxAttestersPerProposal, AttesterCount(7))
	eqs(t, dig2, Attestations(7)[0].Digest)
}

func TestRedFlagsAndFailureSummary(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	stubDAO(map[int64]DAOProposal{
		4: {Title: "Risky change", Author: bob, ExecutorRealm: "gno.land/r/sys/validators/v0"},
	})
	Publish(cross(cur), 4, "Risky change", "gnoland-1", 20, fork1, "fails",
		"high: Changes the validator set\nmed: Sends treasury funds\n", "**FAILS** because the validator set is invalid.", dig1, "")

	page := Render("proposal/4")
	has(t, page, "## Red flags", "🔴 HIGH risk", "- high: Changes the validator set",
		"- med: Sends treasury funds", "This proposal fails and changes no realm pages",
		"[Read full failure note →]("+self+":note/1/1)", "Vote on GovDAO")
	if strings.Index(page, "## Red flags") > strings.Index(page, "| Publisher |") {
		t.Fatal("red flags must be above the publisher table")
	}

	stubDAO(map[int64]DAOProposal{6: {Title: "Quiet", Author: bob, ExecutorRealm: "gno.land/r/gov/dao"}})
	has(t, Render("proposal/6"), "## Red flags", "No red flags found")
}

func TestShortAddressesAndBreadcrumbs(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	AdminAddPoster(cross(cur), bob)
	AdminAddPoster(cross(cur), carol)

	eqs(t, "g12cs4…9sjz", shortAddr(alice))
	eqs(t, "g1jvh5…myyp", shortAddr(bob))
	eqs(t, "[`g12cs4…9sjz`](/u/"+alice.String()+")", addrLink(alice))

	publish(cross(cur), 12, "alice body", dig1)
	testing.SetRealm(testing.NewUserRealm(bob))
	publish(cross(cur), 12, "bob body", dig2)

	// Tables shorten addresses; notes and posters keep full ones.
	for _, route := range []string{"", "proposal/12", "compare/12"} {
		page := Render(route)
		has(t, page, addrLink(alice))
		hasNot(t, page, "| "+alice.String()+" |")
	}
	has(t, Render("note/1/1"), alice.String())
	has(t, Render("posters"), bob.String())

	// Back to all notes on every subpage.
	for _, route := range []string{"proposal/12", "note/1/1", "note/1", "compare/12", "posters"} {
		has(t, Render(route), "[← All notes]("+self+")")
	}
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
