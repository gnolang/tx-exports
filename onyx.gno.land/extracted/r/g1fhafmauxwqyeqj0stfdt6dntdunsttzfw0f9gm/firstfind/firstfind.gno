// Package firstfind is FirstFind: bug bounty programs for Gno.land realms
// where the hunter's priority is proven on-chain.
//
// The problem it solves: in a classic bug bounty a project can answer
// "duplicate" and the hunter has no way to prove who found the bug first.
// The report sits in a private inbox and only the project knows its date.
//
// FirstFind fixes the parts that can be fixed on-chain:
//
//  1. Priority proof. A hunter submits only a sha256 commitment of the report
//     (the report itself stays private until the bug is fixed). The block time
//     and height of that commitment are public forever.
//  2. Verifiable duplicates. A project can mark a report as a duplicate only
//     of an EARLIER report of the same program that it accepted or is still
//     triaging. A "duplicate" of a later report is refused by the realm.
//  3. Money up front. A program exists only with GNOT in escrow that covers
//     its critical tier. Rewards are fixed per severity tier and paid by the
//     realm in the same transaction as the decision.
//  4. No rug while hunters wait. The owner can withdraw the escrow only after
//     closing the program, once no report is pending and a full triage window
//     has passed since closing.
//  5. Public reputation. Every program shows what it paid, how it answered
//     and how many reports it let pass the triage window it promised.
//  6. Coordinated disclosure. Once a report is resolved, its hunter can
//     reveal the text; the realm checks it against the commitment.
//
// What it cannot do: the realm cannot judge a bug. Severity and validity are
// the owner's decision. FirstFind makes that decision public, timed and paid.
package firstfind

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	// MinTierReward is the smallest reward a tier may pay (0.01 GNOT).
	MinTierReward int64 = 10_000
	// MinTriageHours / MaxTriageHours bound the triage window a program promises.
	MinTriageHours int64 = 1
	MaxTriageHours int64 = 24 * 90
	// MaxPendingPerHunter caps open reports per hunter per program (anti-spam).
	MaxPendingPerHunter = 5
	// MaxNameLen etc. bound stored user text.
	MaxNameLen   = 60
	MaxScopeLen  = 600
	MaxReasonLen = 300
	MaxReportLen = 4000
	MinSaltLen   = 16
	// DisclosureDelay lets a hunter reveal a report that was never answered.
	DisclosureDelay = 90 * 24 * time.Hour
)

// Severity tiers.
const (
	Low = iota
	Medium
	High
	Critical
)

var severityNames = []string{"low", "medium", "high", "critical"}

// Report statuses.
const (
	StatusPending   = "pending"
	StatusAccepted  = "accepted"
	StatusDuplicate = "duplicate"
	StatusRejected  = "rejected"
)

// Program is one bug bounty program.
type Program struct {
	ID         int
	Owner      address
	Name       string
	Scope      string
	Tiers      [4]int64 // ugnot per severity
	Escrow     int64    // ugnot held for this program
	TriageSecs int64
	Open       bool
	CreatedAt  time.Time
	ClosedAt   time.Time

	// public reputation
	Reports      int
	Accepted     int
	Duplicates   int
	Rejected     int
	Late         int   // reports answered (or still unanswered) after the triage window
	PaidTotal    int64 // ugnot
	ResponseSecs int64 // sum of response times of answered reports
	Answered     int
	Funded       int64 // ugnot ever deposited
	Withdrawn    int64
}

// Report is one sealed report.
type Report struct {
	ID          int
	ProgramID   int
	Hunter      address
	Commitment  string
	SubmittedAt time.Time
	Height      int64
	Status      string
	Severity    int // valid when accepted
	DuplicateOf int // valid when duplicate
	Reason      string
	ResolvedAt  time.Time
	Late        bool
	Paid        int64
	Revealed    bool
	Text        string
}

var (
	programs    avl.Tree // id -> *Program
	reports     avl.Tree // id -> *Report
	commitments avl.Tree // commitment -> report id
	hunterPaid  avl.Tree // address string -> int64
	nextProgram int
	nextReport  int
	totalEscrow int64
)

// ---------------------------------------------------------------- programs

// CreateProgram opens a bounty program. Send the initial escrow with the call
// (gnokey maketx call -send "<amount>ugnot"). It must cover the critical tier.
// Tiers are ugnot and must be increasing: low < medium < high < critical.
func CreateProgram(cur realm, name, scope string, low, medium, high, critical, triageHours int64) int {
	caller := cur.Previous().Address()
	amount := mustReceiveUgnot(cur)

	name = strings.TrimSpace(name)
	scope = strings.TrimSpace(scope)
	if name == "" || len(name) > MaxNameLen {
		panic("name must be 1-" + strconv.Itoa(MaxNameLen) + " bytes")
	}
	if scope == "" || len(scope) > MaxScopeLen {
		panic("scope must be 1-" + strconv.Itoa(MaxScopeLen) + " bytes")
	}
	if low < MinTierReward {
		panic("low tier must be at least " + gnot(MinTierReward))
	}
	if !(low < medium && medium < high && high < critical) {
		panic("tiers must increase: low < medium < high < critical")
	}
	if triageHours < MinTriageHours || triageHours > MaxTriageHours {
		panic("triage window must be 1-2160 hours")
	}
	if amount < critical {
		panic("escrow must cover the critical tier (" + gnot(critical) + ")")
	}

	nextProgram++
	p := &Program{
		ID:         nextProgram,
		Owner:      caller,
		Name:       name,
		Scope:      scope,
		Tiers:      [4]int64{low, medium, high, critical},
		Escrow:     amount,
		Funded:     amount,
		TriageSecs: triageHours * 3600,
		Open:       true,
		CreatedAt:  time.Now(),
	}
	programs.Set(key(p.ID), p)
	totalEscrow += amount
	chain.Emit("ProgramCreated", "id", key(p.ID), "owner", caller.String(), "escrow", strconv.FormatInt(amount, 10))
	return p.ID
}

// Fund adds GNOT to a program's escrow. Anyone may fund an open program.
// Funds become part of the escrow; leftovers return to the owner on withdraw.
func Fund(cur realm, programID int) {
	amount := mustReceiveUgnot(cur)
	p := mustProgram(programID)
	if !p.Open {
		panic("program is closed")
	}
	p.Escrow += amount
	p.Funded += amount
	totalEscrow += amount
	chain.Emit("ProgramFunded", "id", key(p.ID), "from", cur.Previous().Address().String(), "amount", strconv.FormatInt(amount, 10))
}

// CloseProgram stops new submissions. Owner only. Pending reports must still
// be answered; the escrow stays locked for them.
func CloseProgram(cur realm, programID int) {
	p := mustProgram(programID)
	mustOwner(cur, p)
	if !p.Open {
		panic("program already closed")
	}
	p.Open = false
	p.ClosedAt = time.Now()
	chain.Emit("ProgramClosed", "id", key(p.ID))
}

// Withdraw returns the remaining escrow to the owner. Allowed only when the
// program is closed, no report is pending, and a full triage window has passed
// since closing (so a hunter who submitted just before closing is protected).
func Withdraw(cur realm, programID int) {
	p := mustProgram(programID)
	mustOwner(cur, p)
	if p.Open {
		panic("close the program first")
	}
	if pendingCount(p.ID) > 0 {
		panic("reports are still pending")
	}
	if time.Now().Before(p.ClosedAt.Add(time.Duration(p.TriageSecs) * time.Second)) {
		panic("escrow unlocks one triage window after closing")
	}
	if p.Escrow == 0 {
		panic("nothing to withdraw")
	}
	amount := p.Escrow
	p.Escrow = 0
	p.Withdrawn += amount
	totalEscrow -= amount
	send(cur, p.Owner, amount)
	chain.Emit("ProgramWithdrawn", "id", key(p.ID), "amount", strconv.FormatInt(amount, 10))
}

// ----------------------------------------------------------------- reports

// Submit files a sealed report: only the commitment is stored.
// commitment = lowercase hex sha256(salt + ":" + reportText), computed locally
// (see Commitment for the exact format). Returns the report id. The block time
// and height of this call are the hunter's public proof of priority.
func Submit(cur realm, programID int, commitment string) int {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls may submit")
	}
	hunter := cur.Previous().Address()
	p := mustProgram(programID)
	if !p.Open {
		panic("program is closed")
	}
	if hunter == p.Owner {
		panic("the owner cannot submit to its own program")
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if !isHex64(commitment) {
		panic("commitment must be 64 hex characters (sha256)")
	}
	if commitments.Has(commitment) {
		panic("commitment already used")
	}
	if pendingByHunter(p.ID, hunter) >= MaxPendingPerHunter {
		panic("too many pending reports for this hunter")
	}

	nextReport++
	r := &Report{
		ID:          nextReport,
		ProgramID:   p.ID,
		Hunter:      hunter,
		Commitment:  commitment,
		SubmittedAt: time.Now(),
		Height:      runtime.ChainHeight(),
		Status:      StatusPending,
	}
	reports.Set(key(r.ID), r)
	commitments.Set(commitment, r.ID)
	p.Reports++
	chain.Emit("ReportSubmitted", "id", key(r.ID), "program", key(p.ID), "hunter", hunter.String(), "commitment", commitment)
	return r.ID
}

// Accept confirms a report with a severity ("low", "medium", "high",
// "critical") and pays that tier from the escrow to the hunter in the same
// transaction. Owner only. Also works on a late report.
func Accept(cur realm, reportID int, severity string) {
	r := mustReport(reportID)
	p := mustProgram(r.ProgramID)
	mustOwner(cur, p)
	mustPending(r)
	sev := parseSeverity(severity)
	amount := p.Tiers[sev]
	if p.Escrow < amount {
		panic("escrow too low for this tier: fund the program first")
	}
	resolve(p, r, StatusAccepted)
	r.Severity = sev
	r.Paid = amount
	p.Accepted++
	p.Escrow -= amount
	p.PaidTotal += amount
	totalEscrow -= amount
	prev := int64(0)
	if hunterPaid.Has(r.Hunter.String()) {
		prev = hunterPaid.Get(r.Hunter.String()).(int64)
	}
	hunterPaid.Set(r.Hunter.String(), prev+amount)
	send(cur, r.Hunter, amount)
	chain.Emit("ReportAccepted", "id", key(r.ID), "severity", severityNames[sev], "paid", strconv.FormatInt(amount, 10))
}

// MarkDuplicate closes a report as a duplicate of an earlier report of the same
// program. The realm refuses it unless the original was submitted strictly
// before this one and was accepted or is still pending. Owner only.
func MarkDuplicate(cur realm, reportID, originalID int) {
	r := mustReport(reportID)
	p := mustProgram(r.ProgramID)
	mustOwner(cur, p)
	mustPending(r)
	if originalID == reportID {
		panic("a report cannot duplicate itself")
	}
	o := mustReport(originalID)
	if o.ProgramID != r.ProgramID {
		panic("original belongs to another program")
	}
	if !earlier(o, r) {
		panic("original was submitted after this report: this one has priority")
	}
	if o.Status != StatusAccepted && o.Status != StatusPending {
		panic("original must be accepted or pending")
	}
	resolve(p, r, StatusDuplicate)
	r.DuplicateOf = o.ID
	p.Duplicates++
	chain.Emit("ReportDuplicate", "id", key(r.ID), "of", key(o.ID))
}

// Reject closes a report as invalid with a short public reason. Owner only.
func Reject(cur realm, reportID int, reason string) {
	r := mustReport(reportID)
	p := mustProgram(r.ProgramID)
	mustOwner(cur, p)
	mustPending(r)
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > MaxReasonLen {
		panic("reason must be 1-300 bytes")
	}
	resolve(p, r, StatusRejected)
	r.Reason = reason
	p.Rejected++
	chain.Emit("ReportRejected", "id", key(r.ID))
}

// Reveal publishes the report text once the report is resolved, or once it
// has waited DisclosureDelay without an answer. Hunter only. The realm checks
// sha256(salt + ":" + text) against the stored commitment.
func Reveal(cur realm, reportID int, text, salt string) {
	r := mustReport(reportID)
	if cur.Previous().Address() != r.Hunter {
		panic("only the hunter can reveal")
	}
	if r.Revealed {
		panic("already revealed")
	}
	if r.Status == StatusPending && time.Now().Before(r.SubmittedAt.Add(DisclosureDelay)) {
		panic("wait for the program's answer (or 90 days) before disclosing")
	}
	if len(text) == 0 || len(text) > MaxReportLen {
		panic("report text must be 1-4000 bytes")
	}
	if Commitment(text, salt) != r.Commitment {
		panic("text and salt do not match the commitment")
	}
	r.Revealed = true
	r.Text = text
	chain.Emit("ReportRevealed", "id", key(r.ID))
}

// Commitment returns lowercase hex sha256(salt + ":" + text), the value Submit
// expects. Compute it locally: evaluating it on a public node shows the text
// to that node. The salt must be at least 16 bytes.
func Commitment(text, salt string) string {
	if len(salt) < MinSaltLen {
		panic("salt must be at least 16 bytes")
	}
	sum := sha256.Sum256([]byte(salt + ":" + text))
	return hex.EncodeToString(sum[:])
}

// ------------------------------------------------------------- read helpers

// GetProgram returns a copy of a program.
func GetProgram(id int) Program { return *mustProgram(id) }

// GetReport returns a copy of a report.
func GetReport(id int) Report { return *mustReport(id) }

// IsLate reports whether a report is (or was answered) past its triage window.
func IsLate(id int) bool {
	r := mustReport(id)
	if r.Status != StatusPending {
		return r.Late
	}
	p := mustProgram(r.ProgramID)
	return time.Now().After(deadline(p, r))
}

// TotalEscrow is the ugnot the realm holds for all programs together.
func TotalEscrow() int64 { return totalEscrow }

// HasActiveProgram tells other realms whether an address runs an open program
// with escrow. Realms can import FirstFind to show a "bug bounty" badge.
func HasActiveProgram(owner address) bool {
	found := false
	programs.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Program)
		if p.Owner == owner && p.Open && p.Escrow >= p.Tiers[Critical] {
			found = true
			return true
		}
		return false
	})
	return found
}

// ------------------------------------------------------------------ internal

func resolve(p *Program, r *Report, status string) {
	now := time.Now()
	r.Late = now.After(deadline(p, r))
	if r.Late {
		p.Late++
	}
	r.Status = status
	r.ResolvedAt = now
	p.Answered++
	p.ResponseSecs += now.Unix() - r.SubmittedAt.Unix()
}

func deadline(p *Program, r *Report) time.Time {
	return r.SubmittedAt.Add(time.Duration(p.TriageSecs) * time.Second)
}

// earlier orders reports by block height, then by id within one block.
func earlier(a, b *Report) bool {
	if a.Height != b.Height {
		return a.Height < b.Height
	}
	return a.ID < b.ID
}

func mustReceiveUgnot(cur realm) int64 {
	// OriginSend describes coins that really landed here only for a direct
	// user call (see r/demo/defi/atomicswap).
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls may send coins")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("send ugnot (and only ugnot) with this call")
	}
	return sent[0].Amount
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

func mustOwner(cur realm, p *Program) {
	if cur.Previous().Address() != p.Owner {
		panic("only the program owner can do this")
	}
}

func mustPending(r *Report) {
	if r.Status != StatusPending {
		panic("report is already " + r.Status)
	}
}

func mustProgram(id int) *Program {
	v := programs.Get(key(id))
	if v == nil {
		panic("program not found")
	}
	return v.(*Program)
}

func mustReport(id int) *Report {
	v := reports.Get(key(id))
	if v == nil {
		panic("report not found")
	}
	return v.(*Report)
}

func pendingCount(programID int) int {
	n := 0
	reports.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Report)
		if r.ProgramID == programID && r.Status == StatusPending {
			n++
		}
		return false
	})
	return n
}

func pendingByHunter(programID int, hunter address) int {
	n := 0
	reports.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Report)
		if r.ProgramID == programID && r.Hunter == hunter && r.Status == StatusPending {
			n++
		}
		return false
	})
	return n
}

func parseSeverity(s string) int {
	s = strings.ToLower(strings.TrimSpace(s))
	for i, n := range severityNames {
		if n == s {
			return i
		}
	}
	panic("severity must be low, medium, high or critical")
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// key zero-pads ids so the avl tree iterates in numeric order.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}
