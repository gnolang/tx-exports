// Package aqualedger is AquaLedger — Community Water Points on Gno.land.
//
// A public, tamper-evident registry of community water points: where
// they are, whether they work, and whether the water has been tested.
// Communities register their water points (boreholes, wells, public
// taps), keep their working status up to date, report breakdowns, log
// water-quality test results, and raise repair funds per water point.
// Everything is stored on-chain, so the record is public,
// tamper-evident, and cannot be quietly edited or lost the way paper
// logbooks and spreadsheet registers are.
//
// Around the world, a large share of community water points are broken
// at any given time, and breakdowns and water-quality results are
// tracked on paper — or not at all — so nobody has a trusted, shared
// record of which points work, which ones failed, or whether the water
// was ever tested. AquaLedger works for any community, NGO, utility,
// or country.
//
// NOTE: this project is unrelated to the EU aquaculture project of the
// same name ("AquaLedger"); any resemblance is coincidental.
package aqualedger

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------------------
// Data model
// ---------------------------------------------------------------------------

// The three working statuses a water point can be in. They are plain
// strings so they render readably and can be passed directly from gnokey.
const (
	StatusWorking     = "Working"
	StatusNeedsRepair = "Needs Repair"
	StatusBroken      = "Broken"
)

// The three states of a repair proposal.
const (
	ProposalProposed  = "Proposed"
	ProposalFunded    = "Funded"
	ProposalCompleted = "Completed"
)

// denomUGNOT is the only coin the repair fund accepts: native GNOT,
// denominated in ugnot (1 GNOT = 1,000,000 ugnot).
const denomUGNOT = "ugnot"

// WaterPoint is one registered source of water: a borehole, a hand pump,
// a public tap stand, a well, and so on.
type WaterPoint struct {
	ID           int
	Name         string // e.g. "Market Ward Borehole"
	Type         string // e.g. "Borehole", "Hand Pump", "Public Tap", "Well"
	Community    string // village, ward, street or institution it serves
	Latitude     string // GPS latitude as a string, e.g. "7.1667"
	Longitude    string // GPS longitude as a string, e.g. "3.3500"
	Status       string // one of the Status* constants above
	RegisteredBy string // on-chain address (g1...) of whoever registered it
	BreakdownCnt int    // how many breakdowns have been reported
	QualityTests int    // how many water-quality tests have been logged
}

// BreakdownReport is a single report that a water point has failed.
type BreakdownReport struct {
	ID          int
	PointID     int
	Description string // what failed, e.g. "Pump handle snapped, no water"
	Reporter    string // on-chain address of the reporter
}

// QualityTest is a single water-quality test result logged against a
// water point: what was measured, the reading, and the verdict.
type QualityTest struct {
	ID        int
	PointID   int
	Parameter string // e.g. "pH", "Turbidity", "E. coli", "Nitrate"
	Value     string // the reading, e.g. "7.2", "4 NTU", "0 CFU/100ml"
	Result    string // free-text verdict, e.g. "Safe", "Unsafe - treat before drinking"
	Tester    string // name/organisation of whoever carried out the test
	LoggedBy  string // on-chain address that submitted the record
}

// RepairContribution is one community contribution to a water point's
// repair fund. The amount is real ugnot sent with the contributing
// transaction (see ContributeToRepair): the coins sit in the realm's
// balance until a completed repair pays them out.
type RepairContribution struct {
	ID          int
	PointID     int
	Contributor string // on-chain address of the contributor
	Amount      int64  // ugnot sent with the contribution
}

// RepairProposal is a priced repair job for a water point, proposed by
// anyone and carried out by a named repairer. It moves Proposed ->
// Funded (once the point's pool covers the cost) -> Completed (when
// the repairer finishes the work, at which point the cost is paid
// from the realm's balance to the repairer).
type RepairProposal struct {
	ID          int
	PointID     int
	Description string  // what the repair covers, e.g. "Replace pump cylinder"
	Cost        int64   // price of the repair, in ugnot
	Repairer    address // who does the work and gets paid on completion
	Proposer    string  // on-chain address that proposed the repair
	Status      string  // one of the Proposal* constants above
	Paid        int64   // ugnot actually paid out (0 until Completed)
}

// Realm state. Top-level variables in a realm are persisted to chain
// state after every transaction. Slices are kept in registration order,
// so ID == index+1 and lookups stay trivially simple and auditable.
var (
	points        []WaterPoint
	reports       []BreakdownReport
	tests         []QualityTest
	contributions []RepairContribution
	proposals     []RepairProposal

	// seeded records whether the demo data has been loaded (see
	// SeedDemoData). It can only ever go from false to true.
	seeded   bool
	seededBy string // address that seeded the demo data (usually the deployer)
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// caller returns the address that invoked the current crossing function.
// Identity is taken from the live crossing frame (cur.Previous()), never
// from a caller-supplied parameter, so it cannot be spoofed.
func caller(cur realm) string {
	if !cur.IsCurrent() {
		panic("aqualedger: spoofed realm frame")
	}
	return cur.Previous().Address().String()
}

// findPoint returns the index of the water point with the given ID.
func findPoint(id int) int {
	for i := range points {
		if points[i].ID == id {
			return i
		}
	}
	return -1
}

// findProposal returns the index of the repair proposal with the given ID.
func findProposal(id int) int {
	for i := range proposals {
		if proposals[i].ID == id {
			return i
		}
	}
	return -1
}

// validStatus reports whether s is one of the three known statuses.
func validStatus(s string) bool {
	return s == StatusWorking || s == StatusNeedsRepair || s == StatusBroken
}

// testVerdict classifies a free-text test result: "failed" when it says
// Unsafe/Fail, "passed" when it says Safe/Pass, "unclear" otherwise.
// "Unsafe" is checked before "Safe" because it contains "safe".
func testVerdict(result string) string {
	r := strings.ToLower(result)
	if strings.Contains(r, "unsafe") || strings.Contains(r, "fail") {
		return "failed"
	}
	if strings.Contains(r, "safe") || strings.Contains(r, "pass") {
		return "passed"
	}
	return "unclear"
}

// detailLink builds the gnoweb URL of one water point's detail page.
// gnoweb addresses a realm's render path as "/r/<pkgpath>:<path>", so
// the link is absolute and keeps working after the realm is deployed
// under its address namespace: the path is read from the live realm
// context, never hardcoded. (The earlier relative ":/<id>" form did
// not render as a link in gnoweb.)
func detailLink(id int) string {
	pkgPath := unsafe.CurrentRealm().PkgPath()
	return strings.TrimPrefix(pkgPath, "gno.land") + ":/" + strconv.Itoa(id)
}

// barChart draws a text bar of up to width blocks, scaled to max.
// Used by Render for the at-a-glance status chart (plain text, so it
// renders identically in gnoweb, terminals and Markdown).
func barChart(count, max, width int) string {
	if max <= 0 || count <= 0 {
		return ""
	}
	n := count * width / max
	if n == 0 {
		n = 1
	}
	s := ""
	for i := 0; i < n; i++ {
		s += "█"
	}
	return s
}

// addPoint appends a water point with an explicit status and author.
// RegisterWaterPoint and SeedDemoData both go through here so seeded
// points and user-registered points are stored identically.
func addPoint(name, pointType, community, latitude, longitude, status, by string) int {
	id := len(points) + 1
	points = append(points, WaterPoint{
		ID:           id,
		Name:         name,
		Type:         pointType,
		Community:    community,
		Latitude:     latitude,
		Longitude:    longitude,
		Status:       status,
		RegisteredBy: by,
	})
	return id
}

// addReport appends a breakdown report and updates the point's counters.
func addReport(pointID int, description, reporter string) int {
	rid := len(reports) + 1
	reports = append(reports, BreakdownReport{
		ID:          rid,
		PointID:     pointID,
		Description: description,
		Reporter:    reporter,
	})
	if i := findPoint(pointID); i >= 0 {
		points[i].BreakdownCnt++
	}
	return rid
}

// addTest appends a water-quality test and updates the point's counter.
func addTest(pointID int, parameter, value, result, tester, by string) int {
	tid := len(tests) + 1
	tests = append(tests, QualityTest{
		ID:        tid,
		PointID:   pointID,
		Parameter: parameter,
		Value:     value,
		Result:    result,
		Tester:    tester,
		LoggedBy:  by,
	})
	if i := findPoint(pointID); i >= 0 {
		points[i].QualityTests++
	}
	return tid
}

// addProposal appends a repair proposal in the Proposed state.
func addProposal(pointID int, description string, cost int64, repairer address, proposer string) int {
	pid := len(proposals) + 1
	proposals = append(proposals, RepairProposal{
		ID:          pid,
		PointID:     pointID,
		Description: description,
		Cost:        cost,
		Repairer:    repairer,
		Proposer:    proposer,
		Status:      ProposalProposed,
	})
	return pid
}

// ---------------------------------------------------------------------------
// Public (crossing) functions - state changing
// ---------------------------------------------------------------------------

// RegisterWaterPoint adds a new water point to the registry and returns
// its ID. New points start life with the status "Working".
//
// Example:
//
//	gnokey maketx call -pkgpath "gno.land/r/<addr>/aqualedger" \
//	  -func "RegisterWaterPoint" \
//	  -args "Market Ward Borehole" -args "Borehole" \
//	  -args "Market Ward, Abeokuta" -args "7.1667" -args "3.3500" ...
func RegisterWaterPoint(cur realm, name, pointType, community, latitude, longitude string) int {
	if strings.TrimSpace(name) == "" {
		panic("aqualedger: water point name is required")
	}
	if strings.TrimSpace(community) == "" {
		panic("aqualedger: community is required")
	}
	if strings.TrimSpace(pointType) == "" {
		panic("aqualedger: water point type is required")
	}
	return addPoint(name, pointType, community, latitude, longitude, StatusWorking, caller(cur))
}

// UpdateStatus changes the working status of a water point, e.g. when a
// reported breakdown has been repaired and the point works again.
// status must be "Working", "Needs Repair" or "Broken".
func UpdateStatus(cur realm, id int, status string) string {
	if !validStatus(status) {
		panic("aqualedger: status must be Working, Needs Repair or Broken")
	}
	i := findPoint(id)
	if i < 0 {
		panic("aqualedger: no water point with that ID")
	}
	points[i].Status = status
	return points[i].Name + " is now " + status
}

// ReportBreakdown records that a water point has broken down and marks
// the point "Broken" until somebody repairs it and updates the status.
// It returns the ID of the new breakdown report.
func ReportBreakdown(cur realm, id int, description string) int {
	if strings.TrimSpace(description) == "" {
		panic("aqualedger: breakdown description is required")
	}
	i := findPoint(id)
	if i < 0 {
		panic("aqualedger: no water point with that ID")
	}
	rid := addReport(id, description, caller(cur))
	points[i].Status = StatusBroken
	return rid
}

// LogQualityTest records a water-quality test result against a water
// point and returns the ID of the new test record. The tester is named
// in plain text (a person or organisation, e.g. a local lab), while the
// submitting address is captured from the caller automatically.
func LogQualityTest(cur realm, id int, parameter, value, result, tester string) int {
	if strings.TrimSpace(parameter) == "" {
		panic("aqualedger: test parameter is required")
	}
	if strings.TrimSpace(result) == "" {
		panic("aqualedger: test result is required")
	}
	i := findPoint(id)
	if i < 0 {
		panic("aqualedger: no water point with that ID")
	}
	return addTest(id, parameter, value, result, tester, caller(cur))
}

// ---------------------------------------------------------------------------
// Demo / seed data
// ---------------------------------------------------------------------------

// SeedDemoData loads the built-in demo dataset — 16 water points from
// communities in 8 countries, with breakdown reports, water-quality
// tests (including failed results) and two repair proposals — so the
// registry is worth looking at from the moment it is deployed.
//
// It can only be called once, and it should be called by the deployer
// immediately after deployment (see SETUP.md). This one-shot explicit
// call is used instead of seeding in init(): the official Gno guide
// ("Effective Gno") describes init() as a realm's one-time constructor,
// but an explicit call keeps the choice with the deployer (a clean
// registry stays possible), records who seeded the data, and stays
// trivially testable. The seeded points are illustrative only: generic
// community names and approximate regional coordinates, not real
// facilities or real audits.
func SeedDemoData(cur realm) string {
	if seeded {
		panic("aqualedger: demo data has already been seeded")
	}
	seeded = true
	seededBy = caller(cur)
	seedDemoPoints(seededBy)
	seedDemoReports(seededBy)
	seedDemoTests(seededBy)
	seedDemoProposals(seededBy)
	return "demo data seeded: " + strconv.Itoa(len(points)) + " water points, " +
		strconv.Itoa(len(reports)) + " breakdown reports, " +
		strconv.Itoa(len(tests)) + " water-quality tests, " +
		strconv.Itoa(len(proposals)) + " repair proposals"
}

// seedDemoPoints registers the 16 demo water points: 9 Working,
// 4 Needs Repair, 3 Broken, spread across Nigeria, Kenya, Ghana,
// Uganda, India, Bangladesh, Nepal, Ethiopia, Malawi and Zambia.
// Community names are generic and coordinates are approximate
// regional values — illustrative demo data, not real facilities.
func seedDemoPoints(by string) {
	addPoint("Market Ward Borehole", "Borehole", "Market Ward, Nigeria", "7.1500", "3.3500", StatusWorking, by)
	addPoint("Riverside Hand Pump", "Hand Pump", "Riverside Village, Nigeria", "6.5200", "3.3700", StatusNeedsRepair, by)
	addPoint("Hilltop Community Tap", "Public Tap", "Hilltop Village, Kenya", "-1.2900", "36.8200", StatusWorking, by)
	addPoint("Savanna Borehole", "Borehole", "Savanna Village, Kenya", "-0.5200", "37.4500", StatusBroken, by)
	addPoint("Lakeside Well", "Well", "Lakeside Village, Ghana", "5.6000", "-0.1900", StatusWorking, by)
	addPoint("School Yard Borehole", "Borehole", "School Yard, Ghana", "6.6900", "-1.6200", StatusNeedsRepair, by)
	addPoint("Trading Centre Tap", "Public Tap", "Trading Centre, Uganda", "0.3500", "32.5800", StatusWorking, by)
	addPoint("Valley Spring Well", "Protected Spring", "Valley Village, Uganda", "0.6000", "32.9000", StatusBroken, by)
	addPoint("Village Square Hand Pump", "Hand Pump", "Village Square, India", "26.8500", "80.9500", StatusWorking, by)
	addPoint("Panchayat Borehole", "Borehole", "Panchayat Village, India", "23.2600", "77.4100", StatusNeedsRepair, by)
	addPoint("Riverbank Tube Well", "Tube Well", "Riverbank Village, Bangladesh", "23.8100", "90.4100", StatusWorking, by)
	addPoint("Union Parishad Tap", "Public Tap", "Union Parishad, Bangladesh", "22.3500", "91.8300", StatusBroken, by)
	addPoint("Hillside Spring Tap", "Public Tap", "Hillside Village, Nepal", "27.7200", "85.3200", StatusWorking, by)
	addPoint("Highland Borehole", "Borehole", "Highland Village, Ethiopia", "9.0100", "38.7400", StatusWorking, by)
	addPoint("Lakeshore Hand Pump", "Hand Pump", "Lakeshore Village, Malawi", "-13.9600", "33.7700", StatusNeedsRepair, by)
	addPoint("Compound Borehole", "Borehole", "Compound Area, Zambia", "-15.4100", "28.2800", StatusWorking, by)
}

// seedDemoReports adds one breakdown report for each point that needs
// attention (two for the Savanna Borehole, which failed twice).
func seedDemoReports(by string) {
	addReport(2, "Handle loose, pumping takes twice the effort", by)
	addReport(4, "Pump cylinder worn out, no water at all", by)
	addReport(4, "Rising main leaking at the joints", by)
	addReport(6, "Water turns brown after rain", by)
	addReport(8, "Spring catchment cracked, flow stopped", by)
	addReport(10, "Motor hums but does not lift water", by)
	addReport(12, "Tap stand vandalised, supply pipe disconnected", by)
	addReport(15, "Seal leaking, handle stiff", by)
}

// seedDemoTests logs 20 water-quality tests, 4 of them failed, so the
// registry shows both safe sources and sources that need treatment.
// Tester names are generic roles, not real laboratories.
func seedDemoTests(by string) {
	addTest(1, "pH", "7.1", "Safe", "District water office", by)
	addTest(1, "E. coli", "0 CFU/100ml", "Safe", "District water office", by)
	addTest(2, "Turbidity", "6 NTU", "Safe", "Community water committee", by)
	addTest(3, "pH", "7.4", "Safe", "District water office", by)
	addTest(4, "E. coli", "12 CFU/100ml", "Unsafe - treat before drinking", "Local health post", by)
	addTest(4, "Turbidity", "18 NTU", "Unsafe - cloudy, treat before drinking", "Local health post", by)
	addTest(5, "pH", "6.9", "Safe", "Community water committee", by)
	addTest(6, "Nitrate", "8 mg/L", "Safe", "District water office", by)
	addTest(7, "E. coli", "0 CFU/100ml", "Safe", "District water office", by)
	addTest(7, "pH", "7.0", "Safe", "District water office", by)
	addTest(8, "Turbidity", "22 NTU", "Unsafe - treat before drinking", "Local health post", by)
	addTest(9, "pH", "7.3", "Safe", "Volunteer tester", by)
	addTest(10, "E. coli", "0 CFU/100ml", "Safe", "Community water committee", by)
	addTest(11, "Arsenic", "0.005 mg/L", "Safe", "District water office", by)
	addTest(11, "pH", "7.2", "Safe", "District water office", by)
	addTest(12, "Nitrate", "68 mg/L", "Unsafe - above guideline value", "Local health post", by)
	addTest(13, "pH", "7.0", "Safe", "Volunteer tester", by)
	addTest(14, "Turbidity", "3 NTU", "Safe", "Community water committee", by)
	addTest(15, "E. coli", "0 CFU/100ml", "Safe", "District water office", by)
	addTest(16, "pH", "7.5", "Safe", "Community water committee", by)
}

// seedDemoProposals adds two priced repair jobs for broken points, so
// the repair fund has something to show before anyone contributes.
// The deployer is listed as the contact repairer until a local
// technician is named; both proposals start unfunded (pool 0 ugnot).
func seedDemoProposals(by string) {
	addProposal(4, "Replace pump cylinder and rising main", 250000, address(by), by)
	addProposal(12, "Replace tap stand and reconnect supply pipe", 120000, address(by), by)
}

// ---------------------------------------------------------------------------
// Repair fund - minimal escrow per water point
// ---------------------------------------------------------------------------

// ContributeToRepair sends real ugnot into a water point's repair pool.
// Call it with `-send` (e.g. `-send 500000ugnot`); the coins move into
// the realm's balance and are recorded against the point. Only direct
// user calls are accepted: the send envelope is shared across a call
// chain, so an intermediate realm could otherwise claim a payment it
// never made (the same guard the official atomicswap demo uses).
// Returns the ID of the new contribution record.
func ContributeToRepair(cur realm, pointID int) int {
	if !cur.Previous().IsUserCall() {
		panic("aqualedger: contributions must come from a direct user call")
	}
	i := findPoint(pointID)
	if i < 0 {
		panic("aqualedger: no water point with that ID")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denomUGNOT || sent[0].Amount <= 0 {
		panic("aqualedger: send exactly one coin type (ugnot), amount > 0")
	}
	cid := len(contributions) + 1
	contributions = append(contributions, RepairContribution{
		ID:          cid,
		PointID:     pointID,
		Contributor: caller(cur),
		Amount:      sent[0].Amount,
	})
	return cid
}

// ProposeRepair opens a priced repair job for a water point that needs
// one (status "Needs Repair" or "Broken"). repairer is the address
// that will do the work and be paid when the repair is completed.
// Returns the proposal ID.
func ProposeRepair(cur realm, pointID int, description string, cost int64, repairer address) int {
	if strings.TrimSpace(description) == "" {
		panic("aqualedger: repair description is required")
	}
	if cost <= 0 {
		panic("aqualedger: repair cost must be more than 0 ugnot")
	}
	if repairer.String() == "" {
		panic("aqualedger: a repairer address is required")
	}
	i := findPoint(pointID)
	if i < 0 {
		panic("aqualedger: no water point with that ID")
	}
	if points[i].Status == StatusWorking {
		panic("aqualedger: this water point is working and needs no repair")
	}
	return addProposal(pointID, description, cost, repairer, caller(cur))
}

// MarkRepairFunded flips a Proposed repair to Funded once the point's
// pool covers its cost. Anyone may call it — it only verifies the
// balance; no coins move.
func MarkRepairFunded(cur realm, proposalID int) string {
	i := findProposal(proposalID)
	if i < 0 {
		panic("aqualedger: no repair proposal with that ID")
	}
	if proposals[i].Status != ProposalProposed {
		panic("aqualedger: only a Proposed repair can be marked Funded")
	}
	if RepairPoolBalance(proposals[i].PointID) < proposals[i].Cost {
		panic("aqualedger: repair pool does not cover the repair cost yet")
	}
	proposals[i].Status = ProposalFunded
	return "repair proposal #" + strconv.Itoa(proposalID) + " is now Funded"
}

// CompleteRepair finishes a Funded repair: it pays the repair cost from
// the realm's balance to the named repairer and marks the water point
// Working again. Only the repairer named in the proposal may call it,
// so a bystander cannot trigger a payout.
func CompleteRepair(cur realm, proposalID int) string {
	i := findProposal(proposalID)
	if i < 0 {
		panic("aqualedger: no repair proposal with that ID")
	}
	if proposals[i].Status != ProposalFunded {
		panic("aqualedger: only a Funded repair can be completed")
	}
	if caller(cur) != proposals[i].Repairer.String() {
		panic("aqualedger: only the named repairer can complete this repair")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), proposals[i].Repairer,
		chain.Coins{chain.Coin{Denom: denomUGNOT, Amount: proposals[i].Cost}})
	proposals[i].Status = ProposalCompleted
	proposals[i].Paid = proposals[i].Cost
	if j := findPoint(proposals[i].PointID); j >= 0 {
		points[j].Status = StatusWorking
	}
	return "repair proposal #" + strconv.Itoa(proposalID) + " completed, " +
		strconv.FormatInt(proposals[i].Cost, 10) + " ugnot paid to the repairer"
}

// ---------------------------------------------------------------------------
// Read-only getters
// ---------------------------------------------------------------------------

// PointCount returns how many water points are registered.
func PointCount() int {
	return len(points)
}

// ReportCount returns how many breakdown reports exist in total.
func ReportCount() int {
	return len(reports)
}

// TestCount returns how many water-quality tests have been logged.
func TestCount() int {
	return len(tests)
}

// StatusOf returns the current status of a water point, or "" if the ID
// is unknown.
func StatusOf(id int) string {
	i := findPoint(id)
	if i < 0 {
		return ""
	}
	return points[i].Status
}

// Seeded reports whether the demo data has been loaded.
func Seeded() bool {
	return seeded
}

// SeededBy returns the address that seeded the demo data, or "".
func SeededBy() string {
	return seededBy
}

// ContributionCount returns how many repair contributions exist.
func ContributionCount() int {
	return len(contributions)
}

// ProposalCount returns how many repair proposals exist.
func ProposalCount() int {
	return len(proposals)
}

// RepairPoolBalance returns a water point's repair-fund balance in
// ugnot: contributions received minus payouts for completed repairs.
// It is computed from the ledger every time, so it can never drift
// from the records.
func RepairPoolBalance(pointID int) int64 {
	var balance int64
	for _, c := range contributions {
		if c.PointID == pointID {
			balance += c.Amount
		}
	}
	for _, p := range proposals {
		if p.PointID == pointID {
			balance -= p.Paid
		}
	}
	return balance
}

// TotalRepairRaised returns all ugnot ever contributed to repair funds.
func TotalRepairRaised() int64 {
	var total int64
	for _, c := range contributions {
		total += c.Amount
	}
	return total
}

// TotalRepairPaid returns all ugnot paid out for completed repairs.
func TotalRepairPaid() int64 {
	var total int64
	for _, p := range proposals {
		total += p.Paid
	}
	return total
}

// OpenProposalCount returns how many repair proposals are still
// Proposed or Funded (not yet Completed).
func OpenProposalCount() int {
	n := 0
	for _, p := range proposals {
		if p.Status != ProposalCompleted {
			n++
		}
	}
	return n
}

// ProposalStatus returns a repair proposal's status, or "" if unknown.
func ProposalStatus(id int) string {
	i := findProposal(id)
	if i < 0 {
		return ""
	}
	return proposals[i].Status
}

// ---------------------------------------------------------------------------
// Render - what gnoweb displays
// ---------------------------------------------------------------------------

// Render draws the registry as Markdown. With no path it shows a summary
// of the whole registry plus one line per water point. With a path of
// "/<id>" (e.g. Render("/1")) it shows the full detail of one water
// point, including its breakdown reports, quality-test history and
// repair fund.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# AquaLedger\n\nUnknown water point: " + path
	}
	return renderPoint(id)
}

// renderHome is the registry front page: totals first (so a community,
// an NGO or a local government officer sees the state of the water
// supply at a glance), then the breakdown queue, the repair funds,
// and every registered point.
func renderHome() string {
	working, needsRepair, broken := 0, 0, 0
	passed, failed := 0, 0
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
	for _, t := range tests {
		switch testVerdict(t.Result) {
		case "passed":
			passed++
		case "failed":
			failed++
		}
	}
	total := len(points)
	pctWorking := 0
	if total > 0 {
		pctWorking = working * 100 / total
	}
	maxStatus := working
	if needsRepair > maxStatus {
		maxStatus = needsRepair
	}
	if broken > maxStatus {
		maxStatus = broken
	}

	var b strings.Builder
	b.WriteString("# AquaLedger — Community Water Points on Gno.land\n\n")
	b.WriteString("A public, on-chain record of community water points: ")
	b.WriteString("where they are, whether they work, and whether the water has been tested.\n\n")
	b.WriteString("## Registry summary\n\n")
	b.WriteString("- Water points registered: **" + strconv.Itoa(total) + "**\n")
	b.WriteString("- Working: **" + strconv.Itoa(working) + "** (" + strconv.Itoa(pctWorking) + "% of all points)\n")
	b.WriteString("- Needs repair: **" + strconv.Itoa(needsRepair) + "**\n")
	b.WriteString("- Broken: **" + strconv.Itoa(broken) + "**\n")
	b.WriteString("- Breakdown reports: **" + strconv.Itoa(len(reports)) + "**\n")
	b.WriteString("- Water-quality tests logged: **" + strconv.Itoa(len(tests)) + "** (" +
		strconv.Itoa(passed) + " passed, " + strconv.Itoa(failed) + " failed)\n")
	b.WriteString("- Repair funds raised: **" + strconv.FormatInt(TotalRepairRaised(), 10) + " ugnot**" +
		" (paid out: " + strconv.FormatInt(TotalRepairPaid(), 10) + " ugnot, " +
		strconv.Itoa(OpenProposalCount()) + " open repair proposals)\n")

	if total > 0 {
		b.WriteString("\n### Status at a glance\n\n")
		b.WriteString("```\n")
		b.WriteString("Working      " + barChart(working, maxStatus, 20) + " " + strconv.Itoa(working) + "\n")
		b.WriteString("Needs repair " + barChart(needsRepair, maxStatus, 20) + " " + strconv.Itoa(needsRepair) + "\n")
		b.WriteString("Broken       " + barChart(broken, maxStatus, 20) + " " + strconv.Itoa(broken) + "\n")
		b.WriteString("```\n")
	}

	if total == 0 {
		b.WriteString("\nNo water points registered yet. ")
		b.WriteString("Call `RegisterWaterPoint` to add the first one, or `SeedDemoData` to load the demo dataset.\n")
		return b.String()
	}

	// Breakdown queue: broken points first, then points needing repair,
	// each with its latest breakdown report.
	b.WriteString("\n## Breakdown queue — points needing attention\n\n")
	queued := false
	for _, want := range []string{StatusBroken, StatusNeedsRepair} {
		for _, p := range points {
			if p.Status != want {
				continue
			}
			queued = true
			latest := ""
			for _, r := range reports {
				if r.PointID == p.ID {
					latest = r.Description
				}
			}
			b.WriteString("- **#" + strconv.Itoa(p.ID) + " " + p.Name + "** (" + p.Type + ") - " + p.Community)
			b.WriteString(" - **" + p.Status + "** - " + strconv.Itoa(p.BreakdownCnt) + " breakdown report(s)")
			b.WriteString(" - repair fund: " + strconv.FormatInt(RepairPoolBalance(p.ID), 10) + " ugnot")
			if latest != "" {
				b.WriteString(" - latest: \"" + latest + "\"")
			}
			b.WriteString(" - [details](" + detailLink(p.ID) + ")\n")
		}
	}
	if !queued {
		b.WriteString("Nothing in the queue — every registered water point is working.\n")
	}

	// Repair funds overview.
	b.WriteString("\n## Repair funds\n\n")
	if len(proposals) == 0 {
		b.WriteString("No repair proposals yet. When a point breaks, anyone can propose a priced repair with `ProposeRepair`, and the community can contribute ugnot with `ContributeToRepair`.\n")
	} else {
		for _, p := range proposals {
			if p.Status == ProposalCompleted {
				continue
			}
			b.WriteString("- Proposal #" + strconv.Itoa(p.ID) + " for **#" + strconv.Itoa(p.PointID) + "**: " + p.Description)
			b.WriteString(" - cost " + strconv.FormatInt(p.Cost, 10) + " ugnot, pool " +
				strconv.FormatInt(RepairPoolBalance(p.PointID), 10) + " ugnot - **" + p.Status + "**\n")
		}
	}

	b.WriteString("\n## Water points\n\n")
	for _, p := range points {
		b.WriteString("- **#" + strconv.Itoa(p.ID) + " " + p.Name + "**")
		b.WriteString(" (" + p.Type + ") - " + p.Community)
		b.WriteString(" - Status: **" + p.Status + "**")
		b.WriteString(" - Tests: " + strconv.Itoa(p.QualityTests))
		b.WriteString(" - Repair fund: " + strconv.FormatInt(RepairPoolBalance(p.ID), 10) + " ugnot")
		b.WriteString(" - [details](" + detailLink(p.ID) + ")\n")
	}

	if seeded {
		b.WriteString("\n---\n\n*Demo data: this registry was seeded with illustrative example water points (generic community names, approximate locations) — not real facilities or real audits. Seeded by " + seededBy + ".*\n")
	}
	b.WriteString("\n*Not affiliated with the EU aquaculture project also called AquaLedger.*\n")
	return b.String()
}

// renderPoint draws the full record of a single water point.
func renderPoint(id int) string {
	i := findPoint(id)
	if i < 0 {
		return "# AquaLedger\n\nNo water point with ID " + strconv.Itoa(id) + "."
	}
	p := points[i]

	passed, failed := 0, 0
	for _, t := range tests {
		if t.PointID == id {
			switch testVerdict(t.Result) {
			case "passed":
				passed++
			case "failed":
				failed++
			}
		}
	}

	var b strings.Builder
	b.WriteString("# " + p.Name + "\n\n")
	b.WriteString("- Type: " + p.Type + "\n")
	b.WriteString("- Community: " + p.Community + "\n")
	if p.Latitude != "" || p.Longitude != "" {
		b.WriteString("- Coordinates: " + p.Latitude + ", " + p.Longitude + "\n")
	}
	b.WriteString("- Status: **" + p.Status + "**\n")
	b.WriteString("- Registered by: " + p.RegisteredBy + "\n")

	b.WriteString("\n## Breakdown reports (" + strconv.Itoa(p.BreakdownCnt) + ")\n\n")
	found := false
	for _, r := range reports {
		if r.PointID == id {
			b.WriteString("- Report #" + strconv.Itoa(r.ID) + ": " + r.Description)
			b.WriteString(" (reported by " + r.Reporter + ")\n")
			found = true
		}
	}
	if !found {
		b.WriteString("No breakdowns reported.\n")
	}

	b.WriteString("\n## Water-quality tests (" + strconv.Itoa(p.QualityTests) + ")\n\n")
	if p.QualityTests > 0 {
		b.WriteString(strconv.Itoa(passed) + " passed, " + strconv.Itoa(failed) + " failed.\n\n")
	}
	found = false
	for _, t := range tests {
		if t.PointID == id {
			b.WriteString("- Test #" + strconv.Itoa(t.ID) + ": **" + t.Parameter + "**")
			b.WriteString(" = " + t.Value + " - " + t.Result)
			if t.Tester != "" {
				b.WriteString(" (tested by " + t.Tester + ")")
			}
			b.WriteString("\n")
			found = true
		}
	}
	if !found {
		b.WriteString("No water-quality tests logged yet.\n")
	}

	// Repair fund for this point.
	b.WriteString("\n## Repair fund\n\n")
	b.WriteString("- Pool balance: **" + strconv.FormatInt(RepairPoolBalance(id), 10) + " ugnot**\n")
	found = false
	for _, c := range contributions {
		if c.PointID == id {
			b.WriteString("- Contribution #" + strconv.Itoa(c.ID) + ": " +
				strconv.FormatInt(c.Amount, 10) + " ugnot from " + c.Contributor + "\n")
			found = true
		}
	}
	if !found {
		b.WriteString("- No contributions yet. Contribute with `ContributeToRepair` (send ugnot with the call).\n")
	}
	found = false
	for _, pr := range proposals {
		if pr.PointID == id {
			b.WriteString("- Proposal #" + strconv.Itoa(pr.ID) + ": " + pr.Description +
				" - cost " + strconv.FormatInt(pr.Cost, 10) + " ugnot - **" + pr.Status + "**" +
				" (repairer " + pr.Repairer.String() + ")")
			if pr.Paid > 0 {
				b.WriteString(" - paid " + strconv.FormatInt(pr.Paid, 10) + " ugnot")
			}
			b.WriteString("\n")
			found = true
		}
	}
	if !found {
		b.WriteString("- No repair proposals yet.\n")
	}
	return b.String()
}
