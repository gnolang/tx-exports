package bureau404

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// T19: verification queries and pages agree with the register and never panic.
func TestT19Verify(cur realm, t *testing.T) {
	resetState()
	approve(cur, t, alice, bob, "grass")
	if GetCredentialHolder("B404-V1-GRASS-1") != s(alice) {
		t.Fatalf("holder mismatch")
	}
	for _, id := range []string{"", "B404-V1-GRASS-2", "b404-v1-grass-1", "B404-V1-OPINION-1", strings.Repeat("X", 500), "../x"} {
		if GetCredentialHolder(id) != "" {
			t.Fatalf("unknown credential %q must have no holder", id)
		}
	}
	for _, h := range []string{"", "nope", strings.ToUpper(s(alice)), s(alice) + "q"} {
		if HasPermit(h, "grass") || GetCredentialID(h, "grass") != "" || GetApplicationStatus(h, "grass") != StatusNotApplied {
			t.Fatalf("malformed holder %q must be false", h)
		}
	}
	for _, p := range []string{"", "GRASS", "x"} {
		if HasPermit(s(alice), p) || GetAppealsRemaining(s(alice), p) != 0 {
			t.Fatalf("unknown permit %q must be false", p)
		}
	}
	if GetPolicyVersion() != "V1" {
		t.Fatalf("policy")
	}

	page := Render("verify/B404-V1-GRASS-1")
	expectContains(t, "verify", page, "Status:     VALID")
	expectContains(t, "verify", page, "Holder:     "+s(alice))
	expectContains(t, "verify", page, "Witness:    "+s(bob))
	expectContains(t, "verify", page, "Authority:  "+selfPath)
	expectContains(t, "verify", page, "No legal validity")
	missing := Render("verify/B404-V1-GRASS-9")
	expectContains(t, "missing", missing, "Status: NOT FOUND")
	expectNotContains(t, "missing", missing, "VALID")
}

// T20: every route is safe on malformed input and returns a bounded page.
func TestT20RenderRoutes(cur realm, t *testing.T) {
	resetState()
	approve(cur, t, alice, bob, "grass")
	cases := map[string]string{
		"":                            "# BUREAU 404",
		"departments":                 "# Departments",
		"departments/x":               "# 404: Page Not Found",
		"permit/grass":                "# Permit to Touch Grass",
		"permit/opinion":              "# License to Have an Opinion",
		"permit/busy":                 "# Certificate of Being Unemployed but Busy",
		"permit/nope":                 "# Permit not found",
		"permit":                      "# Permit not found",
		"laws":                        "# The Lawbook",
		"citizen":                     "# Citizen files",
		"citizen/not-an-address":      "# Malformed address",
		"citizen/" + s(alice):         "# Citizen file",
		"citizen/" + s(charlie):       "never been rejected",
		"notice/1":                    "NOTICE OF ADMINISTRATIVE FAILURE",
		"notice/3":                    "NOTICE OF ADMINISTRATIVE SURRENDER",
		"notice/0":                    "# Notice not found",
		"notice/-1":                   "# Notice not found",
		"notice/abc":                  "# Notice not found",
		"notice/99999999999999999999": "# Notice not found",
		"verify":                      "# Verify a certificate",
		"archive":                     "# Archive of Notices",
		"archive/1":                   "Page 1 of 1",
		"archive/0":                   "does not exist",
		"archive/abc":                 "does not exist",
		"archive/7":                   "beyond the end",
		"help":                        "# Help Desk",
		"unknown":                     "# 404: Page Not Found",
		"a/b/c":                       "# 404: Page Not Found",
		"/laws/":                      "# The Lawbook",
		"laws?x=1":                    "# The Lawbook",
		strings.Repeat("a", 201):      "route too long",
	}
	for route, want := range cases {
		out := Render(route)
		expectContains(t, "route "+route, out, want)
		if len(out) > 32000 {
			t.Fatalf("route %q: page too large (%d bytes)", route, len(out))
		}
	}
	home := Render("")
	expectContains(t, "home disclaimer", home, "fictional, satirical bureaucracy")
	expectContains(t, "home tx link", home, "$help&func=Apply&permitID=grass")
	expectContains(t, "citizen credential link", Render("citizen/"+s(alice)), "verify/B404-V1-GRASS-1")
	expectContains(t, "witness given", Render("citizen/"+s(bob)), "USED")
	expectContains(t, "witness received", Render("citizen/"+s(alice)), "Witness authorizations received")
}

// T21: route text cannot inject Markdown, and player input is never stored.
func TestT21MarkdownInjection(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	payloads := []string{
		"[x](javascript:alert(1))",
		"<script>alert(1)</script>",
		"`code`![img](http://evil)",
		"**bold**|table|",
	}
	for _, p := range payloads {
		r := Appeal(cross(cur), "grass", p, p, "")
		expectPrefix(t, "payload appeal", "REJECTED:WRONG_FORM", r)
		for _, route := range []string{"citizen/" + p, "notice/" + p, "verify/" + p, "archive/" + p, "permit/" + p, p} {
			out := Render(route)
			for _, bad := range []string{"javascript:", "<script>", "](http://evil)", "**bold**", "`code`"} {
				expectNotContains(t, "render "+route, out, bad)
			}
		}
	}
	dump := dumpState()
	for _, p := range payloads {
		expectNotContains(t, "stored state", dump, p)
	}
	// Oversized input is refused before anything is stored.
	before := dumpState()
	expectEq(t, "oversized", "ERROR:MALFORMED_FORM", Appeal(cross(cur), "grass", strings.Repeat("A", 10000), "OUTDOORS", ""))
	expectUnchanged(t, "oversized", before)
	expectEq(t, "safeEcho", "xjavascriptalert1", safeEcho("[x](javascript:alert(1))"))
}

// T22: counters move only on real transitions and the archive paginates
// newest first by direct lookup.
func TestT22CountersAndPagination(cur realm, t *testing.T) {
	resetState()
	// One citizen, three permits: three files, one citizen.
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, p := range permitIDs {
		Apply(cross(cur), p)
		Apply(cross(cur), p) // idempotent, must not count
	}
	if applicationCount != 3 || citizenCount != 1 || outcomeCount != 3 || rejectionCount != 3 {
		t.Fatalf("apps=%d cit=%d out=%d rej=%d", applicationCount, citizenCount, outcomeCount, rejectionCount)
	}
	// 42 more citizens apply for grass: 45 outcomes in total.
	for i := 0; i < 42; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("citizen" + itoa(i))))
		Apply(cross(cur), "grass")
	}
	apps, seen, outs, rej, issued, cons := Stats()
	if apps != 45 || seen != 43 || outs != 45 || rej != 45 || issued != 0 || cons != 0 {
		t.Fatalf("stats %d %d %d %d %d %d", apps, seen, outs, rej, issued, cons)
	}
	if permitApplicants[0] != 43 || permitRejections[0] != 43 {
		t.Fatalf("grass ledger")
	}
	p1 := Render("archive/1")
	expectContains(t, "page 1", p1, "Page 1 of 3")
	expectContains(t, "page 1 newest", p1, "notice/45)")
	expectContains(t, "page 1 oldest", p1, "notice/26)")
	expectNotContains(t, "page 1 boundary", p1, "notice/25)")
	expectContains(t, "page 1 older link", p1, "archive/2)")
	if strings.Count(p1, "notice/") != 20 {
		t.Fatalf("page 1 must have 20 rows, got %d", strings.Count(p1, "notice/"))
	}
	p3 := Render("archive/3")
	if strings.Count(p3, "notice/") != 5 {
		t.Fatalf("page 3 must have 5 rows, got %d", strings.Count(p3, "notice/"))
	}
	expectContains(t, "page 3 newer link", p3, "archive/2)")
	expectNotContains(t, "page 3 has no older", p3, "archive/4)")
	expectContains(t, "page 4", Render("archive/4"), "beyond the end")
}

// T25: queries and Render never write state.
func TestT25ReadOnly(cur realm, t *testing.T) {
	resetState()
	approve(cur, t, alice, bob, "grass")
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "opinion")
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	AuthorizeWitness(cross(cur), "opinion", s(charlie))
	RevokeWitness(cross(cur), "opinion", s(charlie))
	before := dumpState()

	for _, a := range []address{alice, bob, charlie, dave} {
		for _, p := range []string{"grass", "opinion", "busy", "nope"} {
			HasPermit(s(a), p)
			GetCredentialID(s(a), p)
			GetApplicationStatus(s(a), p)
			GetAppealsRemaining(s(a), p)
			PreviewAppeal(s(a), p, "FORM-404", "OUTDOORS", s(bob))
		}
		Render("citizen/" + s(a))
	}
	GetCredentialHolder("B404-V1-GRASS-1")
	GetPolicyVersion()
	Stats()
	for _, r := range []string{"", "departments", "permit/grass", "laws", "notice/1", "notice/3", "verify/B404-V1-GRASS-1", "archive", "help", "x"} {
		Render(r)
	}
	expectUnchanged(t, "read-only", before)
}

// PreviewAppeal predicts Appeal exactly, for free.
func TestPreviewMatchesAppeal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	testing.SetRealm(testing.NewUserRealm(alice))
	expectEq(t, "not applied", "ERROR:NOT_APPLIED", PreviewAppeal(s(alice), "grass", "FORM-404", "OUTDOORS", s(bob)))
	Apply(cross(cur), "grass")

	type tc struct{ form, decl, witness, reason string }
	steps := []tc{
		{"FORM-1", "OUTDOORS", "", ReasonWrongForm},
		{"FORM-404", "INSIDE", "", ReasonWrongDeclaration},
		{"FORM-404", "OUTDOORS", "", ReasonMissingWitness},
		{"FORM-404", "OUTDOORS", s(alice), ReasonSelfWitness},
		{"FORM-404", "OUTDOORS", s(charlie), ReasonWitnessUnknown},
		{"FORM-404", "OUTDOORS", s(bob), ReasonNoConsent},
	}
	for i, st := range steps {
		before := dumpState()
		pv := PreviewAppeal(s(alice), "grass", st.form, st.decl, st.witness)
		expectUnchanged(t, "preview", before)
		expectEq(t, "preview "+itoa(i), "WOULD_REJECT:"+st.reason+" appeals_left_after="+itoa(MaxAppeals-i-1), pv)
		got := Appeal(cross(cur), "grass", st.form, st.decl, st.witness)
		expectPrefix(t, "appeal "+itoa(i), "REJECTED:"+st.reason+" ", got)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AuthorizeWitness(cross(cur), "grass", s(alice))
	expectEq(t, "would approve", "WOULD_APPROVE:B404-V1-GRASS-1", PreviewAppeal(s(alice), "grass", "FORM-404", "OUTDOORS", s(bob)))
	expectEq(t, "malformed", "ERROR:MALFORMED_APPLICANT", PreviewAppeal("x", "grass", "", "", ""))
	expectEq(t, "malformed witness", "ERROR:MALFORMED_WITNESS", PreviewAppeal(s(alice), "grass", "", "", "x"))
}
