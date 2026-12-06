package bureau404

import (
	"net/url"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// render_test.gno: V1's T19-T22 and T25 ported, and the render tests of
// DESIGN_V2 section 8.

// lawbookRoutes are the pages that publish law. Gazette-only answers must
// never appear on them.
var lawbookRoutes = []string{
	"", "start", "departments", "laws", "gazette", "help", "pool",
	"laws/grass", "laws/opinion", "laws/busy", "laws/forms", "laws/procrastinate", "laws/exit",
	"permit/grass", "permit/opinion", "permit/busy", "permit/forms", "permit/procrastinate", "permit/exit",
}

// gazetteOnly lists every answer that is published only in the Gazette:
// Schedules C, T, D, W, P and X, the erratum's word, and the forms
// self-referential answers.
func gazetteOnly() []string {
	var out []string
	for _, sched := range [][scheduleRows]string{scheduleC, scheduleT, scheduleD, scheduleW, scheduleP, scheduleX} {
		for _, e := range sched {
			out = append(out, e)
		}
	}
	for _, w := range scheduleW {
		out = append(out, selfReferentialForm(w))
	}
	return append(out, erratumP1Declaration)
}

// T19: verification queries and pages agree with the register and never panic.
func TestT19Verify(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, alice, bob, "grass")
	if GetCredentialHolder("B404-V2-GRASS-1") != s(alice) {
		t.Fatalf("holder mismatch")
	}
	for _, id := range []string{"", "B404-V2-GRASS-2", "b404-v2-grass-1", "B404-V1-GRASS-1", "B404-V2-OPINION-1", strings.Repeat("X", 500), "../x"} {
		if GetCredentialHolder(id) != "" {
			t.Fatalf("unknown credential %q must have no holder", id)
		}
	}
	for _, h := range []string{"", "nope", strings.ToUpper(s(alice)), s(alice) + "q"} {
		if HasPermit(h, "grass") || GetCredentialID(h, "grass") != "" || GetApplicationStatus(h, "grass") != StatusNotApplied || GetCaseRef(h, "grass") != "" {
			t.Fatalf("malformed holder %q must be false", h)
		}
	}
	for _, p := range []string{"", "GRASS", "x", "later"} {
		if HasPermit(s(alice), p) || GetAppealsRemaining(s(alice), p) != 0 || GetCaseRef(s(alice), p) != "" || PoolSize(p) != 0 {
			t.Fatalf("unknown permit %q must be false", p)
		}
	}
	if GetPolicyVersion() != "V2" {
		t.Fatalf("policy")
	}

	page := Render("verify/B404-V2-GRASS-1")
	expectContains(t, "verify", page, "Status:     VALID")
	expectContains(t, "verify", page, "Holder:     "+s(alice))
	expectContains(t, "verify", page, "Witness:    "+s(bob)+"\n")
	expectContains(t, "verify", page, "Clean:      yes")
	expectContains(t, "verify", page, "Authority:  "+selfPath)
	expectContains(t, "verify", page, "No legal validity")
	expectContains(t, "verify share", page, ":share/B404-V2-GRASS-1)")
	missing := Render("verify/B404-V2-GRASS-9")
	expectContains(t, "missing", missing, "Status: NOT FOUND")
	expectNotContains(t, "missing", missing, "VALID")
	expectContains(t, "missing share", Render("share/B404-V2-GRASS-9"), "Status: NOT FOUND")
}

// T20 / TestRenderRoutes: every route renders, bounded, and safe on
// malformed input.
func TestRenderRoutes(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, alice, bob, "grass")
	testing.SetRealm(testing.NewUserRealm(bob))
	OfferPoolWitness(cross(cur), "grass", 2)
	cases := map[string]string{
		"":                            "# BUREAU 404",
		"start":                       "# Start here",
		"start/x":                     "# 404: Page Not Found",
		"departments":                 "# Departments",
		"departments/x":               "# 404: Page Not Found",
		"permit/grass":                "# Permit to Touch Grass",
		"permit/opinion":              "# License to Have an Opinion",
		"permit/busy":                 "# Certificate of Being Unemployed but Busy",
		"permit/forms":                "# Permit to Fill Out Forms",
		"permit/procrastinate":        "# Licence to Procrastinate",
		"permit/exit":                 "# Exit Visa",
		"permit/nope":                 "# Permit not found",
		"permit":                      "# Permit not found",
		"laws":                        "# The Lawbook",
		"laws/grass":                  "# Laws of the Department of Outdoor Affairs",
		"laws/exit":                   "# Laws of the Department of Departures",
		"laws/nope":                   "# Permit not found",
		"gazette":                     "# The Official Gazette",
		"gazette/x":                   "# 404: Page Not Found",
		"citizen":                     "# Citizen files",
		"citizen/not-an-address":      "# Malformed address",
		"citizen/" + s(alice):         "# Citizen file",
		"citizen/" + s(charlie):       "never been rejected",
		"notice/1":                    "NOTICE OF REJECTION",
		"notice/3":                    "NOTICE OF ADMINISTRATIVE SURRENDER",
		"notice/0":                    "# Notice not found",
		"notice/-1":                   "# Notice not found",
		"notice/abc":                  "# Notice not found",
		"notice/99999999999999999999": "# Notice not found",
		"verify":                      "# Verify a certificate",
		"verify/B404-V2-GRASS-1":      "# Certificate of Administrative Survival",
		"share":                       "# Share a certificate",
		"share/B404-V2-GRASS-1":       "https://x.com/intent/post?text=",
		"pool":                        "# The Witness Pool",
		"pool/x":                      "# 404: Page Not Found",
		"records":                     "# Hall of Records",
		"records/x":                   "# 404: Page Not Found",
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
		// Transaction links never prefill a form or a declaration.
		expectNotContains(t, "prefill form "+route, out, "&form=")
		expectNotContains(t, "prefill declaration "+route, out, "&declaration=")
	}
	home := Render("")
	expectContains(t, "home disclaimer", home, "fictional, satirical bureaucracy")
	expectContains(t, "home apply", home, "$help&func=Apply&permitID=grass")
	expectContains(t, "home pool appeal", home, "$help&func=Appeal&permitID=grass&witness=POOL")
	expectContains(t, "home start", home, ":start)")
	expectContains(t, "home week", home, "Licence to Procrastinate")
	expectContains(t, "home countdown", home, "Opens at 2026-12-14 00:00 UTC")
	expectContains(t, "home hall", home, "Licensed Citizen")
	expectContains(t, "start club", Render("start"), "/r/g15qx5d5gj0ts0ydtrhnehakfc7jvymfawlga3c6/grassclub/v2$help&func=EnterClub")
	permit := Render("permit/grass")
	for _, want := range []string{"func=OfferPoolWitness&permitID=grass&count=5", "func=RevokePoolWitness&permitID=grass", "func=ReopenFile&permitID=grass", "| Witness Pool | 2 open offers |"} {
		expectContains(t, "permit action", permit, want)
	}
	closed := Render("permit/exit")
	expectContains(t, "closed permit", closed, "Opens at 2026-12-18 01:00 UTC")
	expectContains(t, "reading ahead", closed, readingAhead)
	expectNotContains(t, "no actions while closed", closed, "func=Apply&")
	expectContains(t, "busy shift", Render("permit/busy"), "| Shift | 0 (the hundreds digit of the height) |")
	expectContains(t, "laws source link", Render("laws/opinion"), "$source&file=schedules.gno")
	alicePage := Render("citizen/" + s(alice))
	expectContains(t, "citizen credential link", alicePage, "verify/B404-V2-GRASS-1")
	expectContains(t, "citizen case ref", alicePage, "`"+refOf(alice, "grass")+"`")
	expectContains(t, "citizen title", alicePage, "**Licensed Citizen** · *Clean Record*")
	expectContains(t, "witness given", Render("citizen/"+s(bob)), "USED")
	expectContains(t, "pool offers", Render("citizen/"+s(bob)), "| GRASS | 2 | 0 |")
	expectContains(t, "witness received", alicePage, "Witness authorizations received")
	expectContains(t, "notice case", Render("notice/1"), "Case:        "+refOf(alice, "grass"))
	expectContains(t, "notice appeal again", Render("notice/2"), "func=Appeal&permitID=grass&witness=POOL")
}

// The lawbook renders Schedules A, B, L and R, and nothing that is
// published only in the Gazette.
func TestRenderNeverShowsGazetteAnswers(cur realm, t *testing.T) {
	freshBureau(afterWeek2)
	approve(cur, t, alice, bob, "grass")
	for _, route := range lawbookRoutes {
		out := Render(route)
		for _, a := range gazetteOnly() {
			expectNotContains(t, "gazette-only answer on "+route, out, a)
		}
	}
	// The design's own check: no Schedule C entry on the opinion laws.
	opinion := Render("laws/opinion")
	for _, e := range scheduleC {
		expectNotContains(t, "laws/opinion", opinion, e)
	}
	expectContains(t, "gazette pointer", opinion, "**Schedule C** (Forms of Choice) is published in the Official Gazette")
	grass := Render("laws/grass")
	for _, sched := range [][scheduleRows]string{scheduleA, scheduleB, scheduleL} {
		for _, e := range sched {
			expectContains(t, "laws/grass", grass, "`"+e+"`")
		}
	}
	busy := Render("laws/busy")
	for _, e := range scheduleR {
		expectContains(t, "laws/busy", busy, "`"+e+"`")
	}
	for i := 1; i <= 9; i++ {
		expectContains(t, "general provisions", Render("laws"), "**§"+itoa(i)+" ")
	}
}

// TestRenderNoticeTiers: appeals 2, 5 and 8 produce tier headers 1, 2 and 3.
func TestRenderNoticeTiers(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	_, d := answers(alice, "grass")
	for i := 0; i < MaxAppeals; i++ {
		Appeal(cross(cur), "grass", "WRONG", d, "")
	}
	// Notice 1 is the application; appeal n is notice n+1.
	n2, n5, n8 := Render("notice/3"), Render("notice/6"), Render("notice/9")
	expectContains(t, "tier 1", n2, "**NOTICE OF REJECTION.**")
	expectContains(t, "tier 2", n5, "**SECOND NOTICE.**")
	expectContains(t, "tier 3", n8, "**FINAL NOTICE.**")
	clue2 := "The Clerk draws your attention to G-02 and, separately, to the calendar."
	clue3 := "It is winter. Laws numbered higher than G-02 exist. §4 exists."
	expectNotContains(t, "tier 1 clue", n2, clue2)
	expectContains(t, "tier 2 clue", n5, clue2)
	expectNotContains(t, "tier 2 nudge", n5, clue3)
	expectContains(t, "tier 3 clue", n8, clue2)
	expectContains(t, "tier 3 nudge", n8, clue3)
	expectContains(t, "appeal line", n8, "Action:      APPEAL 8 OF 8")
	initial := Render("notice/1")
	expectContains(t, "case ref line", initial, "Your Case Reference is `"+refOf(alice, "grass")+"`. Keep it.")
	expectContains(t, "initial law", initial, "**G-01.**")
	// The exhausted file offers no appeal link; its citizen page says when
	// it may be reopened.
	expectContains(t, "reopen at", Render("citizen/"+s(alice)), "reopen at block "+i64toa(baseHeight+CoolingOffBlocks))
}

func TestPoolVerifyShowsViaPool(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "grass")
	f, d := answers(alice, "grass")
	expectPrefix(t, "solo", "APPROVED:B404-V2-GRASS-1", Appeal(cross(cur), "grass", f, d, PoolWitness))
	expectContains(t, "verify", Render("verify/B404-V2-GRASS-1"), "Witness:    "+s(bob)+" (a stranger from the Witness Pool)")
	expectContains(t, "notice", Render("notice/3"), "Witness:     "+s(bob)+" (a stranger from the Witness Pool)")
	expectContains(t, "archive", Render("archive"), "(pool)")
	share := Render("share/B404-V2-GRASS-1")
	expectContains(t, "share card", share, "| Witness: a stranger from the Witness Pool")
	expectContains(t, "share intent", share, "https://x.com/intent/post?text="+url.QueryEscape(shareText("B404-V2-GRASS-1")))
	expectContains(t, "share text", shareText("B404-V2-GRASS-1"),
		"I was rejected by Bureau 404 and found the loophole. B404-V2-GRASS-1 - verify it on chain: ")
	expectContains(t, "share text url", shareText("B404-V2-GRASS-1"), webPath()+":verify/B404-V2-GRASS-1")
	// Card lines are all the same width.
	for _, line := range strings.Split(share, "\n") {
		if strings.HasPrefix(line, "| ") && strings.HasSuffix(line, " |") && len(line) != cardWidth+4 {
			t.Fatalf("card line of %d bytes: %q", len(line), line)
		}
	}
	// A wrong pool appeal is shown with no witness.
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "grass")
	Appeal(cross(cur), "grass", "WRONG", "WRONG", PoolWitness)
	testing.SetRealm(testing.NewUserRealm(dave))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 1)
	testing.SetRealm(testing.NewUserRealm(charlie))
	Appeal(cross(cur), "grass", "WRONG", "WRONG", PoolWitness)
	expectContains(t, "rejected pool notice", Render("notice/6"), "Witness:     POOL (no offer used)")
	expectContains(t, "pool page", Render("pool"), "1. "+citizenLink(dave))
}

func TestFirstTenAndCleanAppeal(cur realm, t *testing.T) {
	freshBureau(julyTime)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "grass")
	OfferPoolWitness(cross(cur), "grass", 5)
	holders := []address{}
	for i := 0; i < FirstTenSize+1; i++ {
		h := testutils.TestAddress("solver" + itoa(i))
		holders = append(holders, h)
		testing.SetRealm(testing.NewUserRealm(h))
		Apply(cross(cur), "grass")
		if PoolSize("grass") == 0 {
			testing.SetRealm(testing.NewUserRealm(bob))
			OfferPoolWitness(cross(cur), "grass", 5)
			testing.SetRealm(testing.NewUserRealm(h))
		}
		f, d := answers(h, "grass")
		if i == 0 {
			Appeal(cross(cur), "grass", "WRONG", d, PoolWitness) // solver0 is not clean
		}
		expectPrefix(t, "solver "+itoa(i), "APPROVED:B404-V2-GRASS-"+itoa(i+1)+" ", Appeal(cross(cur), "grass", f, d, PoolWitness))
	}
	rows := firstTen(permitGrass)
	if len(rows) != FirstTenSize || rows[0].Holder != holders[0] || rows[0].Clean || !rows[1].Clean || rows[9].Cred != "B404-V2-GRASS-10" {
		t.Fatalf("first ten: %v", rows)
	}
	for _, route := range []string{"permit/grass", "records"} {
		out := Render(route)
		expectContains(t, route+" first", out, "| 1 | "+verifyLink("B404-V2-GRASS-1")+" | "+citizenLink(holders[0])+" | no |")
		expectContains(t, route+" tenth", out, verifyLink("B404-V2-GRASS-10"))
		expectNotContains(t, route+" eleventh", out, "B404-V2-GRASS-11")
	}
	records := Render("records")
	if strings.Count(records, "Licensed Citizen") != FirstTenSize+1 {
		t.Fatalf("hall should list 11 holders:\n%s", records)
	}
	expectContains(t, "records totals", records, "| Files | Citizens |")
}

// T21: route text cannot inject Markdown, and player input is never stored.
func TestT21MarkdownInjection(cur realm, t *testing.T) {
	freshBureau(julyTime)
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
		for _, route := range []string{"citizen/" + p, "notice/" + p, "verify/" + p, "share/" + p, "archive/" + p, "permit/" + p, "laws/" + p, p} {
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
	freshBureau(julyTime)
	// One citizen, the four open permits: four files, one citizen.
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, p := range []string{"grass", "opinion", "busy", "forms"} {
		Apply(cross(cur), p)
		Apply(cross(cur), p) // idempotent, must not count
	}
	if applicationCount != 4 || citizenCount != 1 || outcomeCount != 4 || rejectionCount != 4 {
		t.Fatalf("apps=%d cit=%d out=%d rej=%d", applicationCount, citizenCount, outcomeCount, rejectionCount)
	}
	// 41 more citizens apply for grass: 45 outcomes in total.
	for i := 0; i < 41; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("citizen" + itoa(i))))
		Apply(cross(cur), "grass")
	}
	apps, seen, outs, rej, issued, cons := Stats()
	if apps != 45 || seen != 42 || outs != 45 || rej != 45 || issued != 0 || cons != 0 {
		t.Fatalf("stats %d %d %d %d %d %d", apps, seen, outs, rej, issued, cons)
	}
	if permitApplicants[permitGrass] != 42 || permitRejections[permitGrass] != 42 {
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
	if strings.Count(Render(""), "notice/") != homeNoticeRows {
		t.Fatalf("home shows %d latest notices", homeNoticeRows)
	}
}

// T25: queries and Render never write state.
func TestT25ReadOnly(cur realm, t *testing.T) {
	freshBureau(julyTime)
	approve(cur, t, alice, bob, "grass")
	testing.SetRealm(testing.NewUserRealm(charlie))
	Apply(cross(cur), "opinion")
	OfferPoolWitness(cross(cur), "opinion", 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	AuthorizeWitness(cross(cur), "opinion", s(charlie))
	RevokeWitness(cross(cur), "opinion", s(charlie))
	before := dumpState()

	for _, a := range []address{alice, bob, charlie, dave} {
		for _, p := range []string{"grass", "opinion", "busy", "procrastinate", "exit", "nope"} {
			HasPermit(s(a), p)
			GetCredentialID(s(a), p)
			GetApplicationStatus(s(a), p)
			GetAppealsRemaining(s(a), p)
			GetCaseRef(s(a), p)
			PoolSize(p)
			PreviewAppeal(s(a), p, "FORM-404", "OUTDOORS", s(bob))
			PreviewAppeal(s(a), p, "FORM-404", "OUTDOORS", PoolWitness)
		}
		Render("citizen/" + s(a))
	}
	GetCredentialHolder("B404-V2-GRASS-1")
	GetPolicyVersion()
	Stats()
	PoolStats()
	for _, r := range append(lawbookRoutes, "notice/1", "notice/3", "verify/B404-V2-GRASS-1", "share/B404-V2-GRASS-1", "records", "archive", "x") {
		Render(r)
	}
	expectUnchanged(t, "read-only", before)
}
