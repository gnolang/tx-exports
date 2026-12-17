package aqualedger

import (
	"chain"
	"strings"
	"testing"
)

// testUser is the gno test runner's default user address: in `gno test`,
// crossing calls made from a test function arrive with this address as
// cur.Previous(), exactly as a real user's address would on-chain.
const testUser = address("g1p7md9t3jslucwu07zr39akg298nrfj53j9nsya")

// testRepairer is a second test identity (the repairer in fund tests).
// It is the deterministic test address the official atomicswap tests
// use for "sender1" (testutils.TestAddress("sender1")); copied here as
// a literal so the test file needs no network-fetched dependency.
const testRepairer = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")

// reset clears all realm state so each test starts from an empty registry.
func reset() {
	points = nil
	reports = nil
	tests = nil
	contributions = nil
	proposals = nil
	seeded = false
	seededBy = ""
}

func TestRegisterWaterPoint(cur realm, t *testing.T) {
	reset()
	id := RegisterWaterPoint(cross(cur),
		"Elega Market Borehole 1", "Borehole", "Elega, Abeokuta", "7.1667", "3.3500")
	if id != 1 {
		t.Fatalf("expected first ID 1, got %d", id)
	}
	if PointCount() != 1 {
		t.Fatalf("expected 1 point, got %d", PointCount())
	}
	if StatusOf(1) != StatusWorking {
		t.Fatalf("new point should be Working, got %q", StatusOf(1))
	}
	if points[0].RegisteredBy != string(testUser) {
		t.Fatalf("RegisteredBy should be the caller, got %q", points[0].RegisteredBy)
	}

	id2 := RegisterWaterPoint(cross(cur),
		"Community Hand Pump", "Hand Pump", "Elega, Abeokuta", "7.1670", "3.3510")
	if id2 != 2 || PointCount() != 2 {
		t.Fatalf("expected second ID 2 and count 2, got %d / %d", id2, PointCount())
	}
}

func TestValidationHelpers(t *testing.T) {
	// NOTE: panics raised inside a crossing function cannot be recovered
	// by the test runner (the VM finalizes the frame), so input
	// validation is exercised here through the same helpers the public
	// functions use to decide whether to panic.
	if validStatus("Sort of fine") {
		t.Fatalf("invalid status accepted by validStatus")
	}
	for _, s := range []string{StatusWorking, StatusNeedsRepair, StatusBroken} {
		if !validStatus(s) {
			t.Fatalf("valid status %q rejected", s)
		}
	}
	reset()
	if findPoint(7) != -1 {
		t.Fatalf("findPoint on empty registry should be -1")
	}
}

func TestUpdateStatus(cur realm, t *testing.T) {
	reset()
	RegisterWaterPoint(cross(cur), "Borehole A", "Borehole", "Elega", "", "")

	msg := UpdateStatus(cross(cur), 1, StatusNeedsRepair)
	if StatusOf(1) != StatusNeedsRepair {
		t.Fatalf("expected Needs Repair, got %q", StatusOf(1))
	}
	if !strings.Contains(msg, StatusNeedsRepair) {
		t.Fatalf("unexpected return message %q", msg)
	}

	UpdateStatus(cross(cur), 1, StatusWorking)
	if StatusOf(1) != StatusWorking {
		t.Fatalf("expected back to Working, got %q", StatusOf(1))
	}
}

func TestReportBreakdown(cur realm, t *testing.T) {
	reset()
	RegisterWaterPoint(cross(cur), "Borehole A", "Borehole", "Elega", "", "")

	rid := ReportBreakdown(cross(cur), 1, "Pump handle snapped, no water")
	if rid != 1 {
		t.Fatalf("expected report ID 1, got %d", rid)
	}
	if StatusOf(1) != StatusBroken {
		t.Fatalf("breakdown should mark point Broken, got %q", StatusOf(1))
	}
	if ReportCount() != 1 || points[0].BreakdownCnt != 1 {
		t.Fatalf("report not recorded: count=%d pointCnt=%d", ReportCount(), points[0].BreakdownCnt)
	}
	if reports[0].Reporter != string(testUser) {
		t.Fatalf("reporter should be the caller, got %q", reports[0].Reporter)
	}

	// Repair flow: fix it and set it back to Working.
	UpdateStatus(cross(cur), 1, StatusWorking)
	if StatusOf(1) != StatusWorking {
		t.Fatalf("expected Working after repair, got %q", StatusOf(1))
	}
}

func TestLogQualityTest(cur realm, t *testing.T) {
	reset()
	RegisterWaterPoint(cross(cur), "Borehole A", "Borehole", "Elega", "", "")

	tid := LogQualityTest(cross(cur), 1, "pH", "7.2", "Safe", "Sanitova Lab")
	if tid != 1 {
		t.Fatalf("expected test ID 1, got %d", tid)
	}
	LogQualityTest(cross(cur), 1, "E. coli", "0 CFU/100ml", "Safe", "Sanitova Lab")
	if TestCount() != 2 || points[0].QualityTests != 2 {
		t.Fatalf("tests not recorded: count=%d pointCnt=%d", TestCount(), points[0].QualityTests)
	}
	if tests[0].Parameter != "pH" || tests[0].Value != "7.2" || tests[0].Tester != "Sanitova Lab" {
		t.Fatalf("test record fields wrong: %+v", tests[0])
	}
}

func TestUnknownPoint(t *testing.T) {
	reset()
	if StatusOf(99) != "" {
		t.Fatalf("unknown point should have empty status")
	}
	if got := Render("/99"); !strings.Contains(got, "No water point with ID 99") {
		t.Fatalf("unknown point render wrong:\n%s", got)
	}
}

func TestRender(t *testing.T) {
	reset()

	home := Render("")
	if !strings.Contains(home, "AquaLedger") || !strings.Contains(home, "No water points registered yet") {
		t.Fatalf("empty registry render wrong:\n%s", home)
	}
}

func TestRenderWithData(cur realm, t *testing.T) {
	reset()
	RegisterWaterPoint(cross(cur), "Elega Market Borehole 1", "Borehole", "Elega, Abeokuta", "7.1667", "3.3500")
	ReportBreakdown(cross(cur), 1, "Pump handle snapped, no water")
	LogQualityTest(cross(cur), 1, "Turbidity", "4 NTU", "Safe", "Sanitova Lab")

	home := Render("")
	for _, want := range []string{"Elega Market Borehole 1", "Broken", "Water points registered: **1**"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q:\n%s", want, home)
		}
	}

	detail := Render("/1")
	for _, want := range []string{"Elega Market Borehole 1", "Pump handle snapped", "Turbidity", "Sanitova Lab", "7.1667"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("detail render missing %q:\n%s", want, detail)
		}
	}

	missing := Render("/42")
	if !strings.Contains(missing, "No water point with ID 42") {
		t.Fatalf("unknown point render wrong:\n%s", missing)
	}
}

func TestSeedDemoData(cur realm, t *testing.T) {
	reset()
	if Seeded() {
		t.Fatalf("fresh registry should not be seeded")
	}

	msg := SeedDemoData(cross(cur))
	if !Seeded() || SeededBy() != string(testUser) {
		t.Fatalf("seeded flag/by wrong: seeded=%v by=%q", Seeded(), SeededBy())
	}
	if PointCount() != 16 {
		t.Fatalf("expected 16 seeded points, got %d", PointCount())
	}
	if ReportCount() != 8 {
		t.Fatalf("expected 8 seeded breakdown reports, got %d", ReportCount())
	}
	if TestCount() != 20 {
		t.Fatalf("expected 20 seeded quality tests, got %d", TestCount())
	}
	if ProposalCount() != 2 || OpenProposalCount() != 2 {
		t.Fatalf("expected 2 seeded proposals, got %d total / %d open", ProposalCount(), OpenProposalCount())
	}

	// Status mix: 9 Working, 4 Needs Repair, 3 Broken.
	working, needsRepair, broken := 0, 0, 0
	for _, p := range points {
		switch p.Status {
		case StatusWorking:
			working++
		case StatusNeedsRepair:
			needsRepair++
		case StatusBroken:
			broken++
		}
	}
	if working != 9 || needsRepair != 4 || broken != 3 {
		t.Fatalf("seeded status mix wrong: working=%d needsRepair=%d broken=%d", working, needsRepair, broken)
	}

	// Seeded points span several countries.
	countries := map[string]bool{}
	for _, p := range points {
		parts := strings.Split(p.Community, ", ")
		if len(parts) == 2 {
			countries[parts[1]] = true
		}
	}
	if len(countries) < 5 {
		t.Fatalf("seeded points should span several countries, got %d: %v", len(countries), countries)
	}

	// Failed tests exist (E. coli on point 4, Nitrate on point 12).
	failed := 0
	for _, tst := range tests {
		if testVerdict(tst.Result) == "failed" {
			failed++
		}
	}
	if failed != 4 {
		t.Fatalf("expected 4 failed seeded tests, got %d", failed)
	}
	if !strings.Contains(msg, "16 water points") {
		t.Fatalf("unexpected seed message %q", msg)
	}
}

func TestRenderSeeded(cur realm, t *testing.T) {
	reset()
	SeedDemoData(cross(cur))

	home := Render("")
	for _, want := range []string{
		"AquaLedger — Community Water Points on Gno.land",
		"Water points registered: **16**",
		"Working: **9** (56% of all points)",
		"Needs repair: **4**",
		"Broken: **3**",
		"Water-quality tests logged: **20** (16 passed, 4 failed)",
		"Status at a glance",
		"Breakdown queue",
		"Savanna Borehole",
		"Repair funds",
		"/r/g16gksq07hkh6eknacx8xl7pfqw0d8ktdl9lku7q/aqualedger:/4",
		"Not affiliated with the EU aquaculture project",
		"Demo data:",
	} {
		if !strings.Contains(home, want) {
			t.Fatalf("seeded home render missing %q:\n%s", want, home)
		}
	}

	// Detail page of a broken point: history + failed tests + fund.
	detail := Render("/4")
	for _, want := range []string{
		"Savanna Borehole", "Pump cylinder worn out", "E. coli", "Unsafe",
		"0 passed, 2 failed", "Repair fund", "Replace pump cylinder and rising main",
		"Proposed",
	} {
		if !strings.Contains(detail, want) {
			t.Fatalf("seeded detail render missing %q:\n%s", want, detail)
		}
	}
}

func TestRepairFund(cur realm, t *testing.T) {
	reset()
	RegisterWaterPoint(cross(cur), "Borehole A", "Borehole", "Elega", "", "")
	ReportBreakdown(cross(cur), 1, "Pump handle snapped, no water")
	if StatusOf(1) != StatusBroken {
		t.Fatalf("expected Broken after report, got %q", StatusOf(1))
	}

	// Fund the realm so it can pay the repairer out.
	pkgAddr := chain.PackageAddress("gno.land/r/g16gksq07hkh6eknacx8xl7pfqw0d8ktdl9lku7q/aqualedger")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})

	// Contribute 500000 ugnot as a community member. NOTE: SetRealm
	// must be called directly in the test body — it patches the
	// current frame's cur in place, so calling it from a helper
	// function patches the helper's frame instead and has no effect.
	testing.SetRealm(testing.NewUserRealm(testRepairer))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})
	cid := ContributeToRepair(cross(cur), 1)
	if cid != 1 || ContributionCount() != 1 {
		t.Fatalf("contribution not recorded: id=%d count=%d", cid, ContributionCount())
	}
	if RepairPoolBalance(1) != 500000 {
		t.Fatalf("expected pool 500000, got %d", RepairPoolBalance(1))
	}
	if TotalRepairRaised() != 500000 {
		t.Fatalf("expected total raised 500000, got %d", TotalRepairRaised())
	}

	// Propose a 400000 ugnot repair by the test repairer.
	pid := ProposeRepair(cross(cur), 1, "Replace pump handle and seals", 400000, testRepairer)
	if pid != 1 || ProposalStatus(1) != ProposalProposed {
		t.Fatalf("proposal wrong: id=%d status=%q", pid, ProposalStatus(1))
	}
	if OpenProposalCount() != 1 {
		t.Fatalf("expected 1 open proposal, got %d", OpenProposalCount())
	}

	// Mark it funded (pool 500000 covers cost 400000).
	msg := MarkRepairFunded(cross(cur), 1)
	if ProposalStatus(1) != ProposalFunded || !strings.Contains(msg, "Funded") {
		t.Fatalf("proposal should be Funded, got %q / %q", ProposalStatus(1), msg)
	}

	// Only the named repairer can complete it and get paid.
	testing.SetRealm(testing.NewUserRealm(testRepairer))
	done := CompleteRepair(cross(cur), 1)
	if ProposalStatus(1) != ProposalCompleted {
		t.Fatalf("proposal should be Completed, got %q", ProposalStatus(1))
	}
	if !strings.Contains(done, "400000 ugnot paid") {
		t.Fatalf("unexpected completion message %q", done)
	}
	if StatusOf(1) != StatusWorking {
		t.Fatalf("point should be Working after repair, got %q", StatusOf(1))
	}
	if RepairPoolBalance(1) != 100000 {
		t.Fatalf("expected pool 100000 after payout, got %d", RepairPoolBalance(1))
	}
	if TotalRepairPaid() != 400000 || OpenProposalCount() != 0 {
		t.Fatalf("paid=%d open=%d, expected 400000 / 0", TotalRepairPaid(), OpenProposalCount())
	}

	// The completed repair shows on the point's detail page.
	detail := Render("/1")
	for _, want := range []string{"Completed", "paid 400000 ugnot", "Pool balance: **100000 ugnot**"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("detail render missing %q:\n%s", want, detail)
		}
	}
}
