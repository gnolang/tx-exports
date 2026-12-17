// Package termin is Termin v2.1 — "termin tiga tanda tangan" (a payment
// milestone, three signatures): a construction milestone sign-off ledger.
//
// A building project is run by parties who do not fully trust each other's
// paperwork: the owner who pays, the architect who certifies the work, and
// the contractor who builds it. Termin v2 adds a fourth, optional signer —
// an agent attester — and three locks that v1 (buildsignoff) did not have:
//
//  1. Locked spec checklist. AddMilestone stores the sha256 hash of the
//     specification checklist agreed before work starts. The hash can never
//     be edited. SubmitEvidence must present the exact same checklist hash;
//     a mismatch aborts, so evidence can never quietly answer a different
//     (easier) spec than the one that was locked.
//  2. Agent attester. A project may register one attester address (an AI
//     agent that inspects the evidence bundle). Attest records its verdict
//     on-realm BEFORE any human approval, one attestation per evidence
//     revision, and v2.1 enforces that order both ways: when an attester
//     is registered, Approve aborts until the current revision has been
//     attested. The agent attests; humans decide — attestation never
//     replaces the architect + owner sign-off, and a negative verdict does
//     not auto-block, but it is public forever.
//  3. Dispute freeze. Reject freezes the milestone: the evidence, both
//     sign-offs and the attestation of that revision are snapshotted into
//     an immutable history and cannot be edited or deleted. The only way
//     out of a freeze is a brand-new evidence revision by the contractor,
//     hash-chained to the frozen one. An approved milestone is final and
//     can never be frozen retroactively.
//
// v2.1 hardening (mainnet-first patch over the Onyx testnet v2): Render
// escapes markdown link syntax in user text and percent-encodes the
// evidence URL, hashes must be exactly "sha256:" + 64 hex characters,
// milestone scope locks once the first human approval is recorded (each
// milestone stores its creation height), and a dispute-freeze snapshot
// also preserves the evidence URL and contractor note.
//
// The realm holds no money at all: it is the certification layer that sits
// before any payment. Authorization uses the immediate caller
// (cur.Previous()), never the transaction origin, and every mutating call
// must be a direct user call, so a hostile realm cannot act on behalf of a
// party who merely signed a call somewhere else.
package terminv21

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Milestone lifecycle states.
const (
	StatusPlanned   = "planned"
	StatusSubmitted = "submitted"
	StatusApproved  = "approved"
	StatusFrozen    = "frozen" // rejected in dispute; revision snapshotted
)

// Attester verdicts.
const (
	VerdictPass    = "pass"
	VerdictConcern = "concern"
	VerdictFail    = "fail"
)

// Input bounds keep Render output and storage predictable.
const (
	maxNameLen   = 96
	maxDetailLen = 280
	maxURLLen    = 256
	maxNoteLen   = 280
	fullWeight   = 10000 // basis points
)

type Project struct {
	ID           int
	Name         string
	Location     string
	Owner        address
	Architect    address
	Contractor   address
	Attester     address // optional agent attester; "" = none registered
	CreatedBy    address
	CreatedAt    int64 // block height
	MilestoneIDs []int
	PlannedBps   int // sum of milestone weights, never above fullWeight
}

// RevisionRecord is the immutable snapshot of one frozen (rejected)
// revision: its evidence, sign-offs and attestation exactly as they stood
// when the dispute froze them. Records are append-only; nothing edits them.
type RevisionRecord struct {
	Revision      int
	EvidenceHash  string
	EvidenceURL   string
	EvidenceNote  string
	PrevHash      string
	ChecklistHash string
	SubmittedAt   int64
	ArchitectOK   bool
	ArchitectNote string
	ArchitectAt   int64
	OwnerOK       bool
	OwnerNote     string
	OwnerAt       int64
	AttestVerdict string
	AttestNote    string
	AttestAt      int64
	RejectedBy    address
	RejectReason  string
	RejectedAt    int64
}

type Milestone struct {
	ID        int
	ProjectID int
	Title     string
	Detail    string
	WeightBps int
	Status    string
	CreatedAt int64 // block height when scope + checklist were locked

	// Locked spec checklist hash, fixed at AddMilestone, never editable.
	ChecklistHash string

	// Evidence, as last submitted by the contractor.
	EvidenceHash           string
	EvidenceURL            string
	EvidenceNote           string
	SubmittedChecklistHash string // must equal ChecklistHash (enforced)
	Revision               int    // 0 = never submitted, 1 = first, ...
	PrevHash               string // hash replaced by the current revision
	SubmittedAt            int64

	// Agent attestation for the current revision (before human sign-off).
	AttestVerdict string
	AttestNote    string
	AttestAt      int64

	// Two-key human sign-off, locked per revision once recorded.
	ArchitectOK   bool
	ArchitectNote string
	ArchitectAt   int64
	OwnerOK       bool
	OwnerNote     string
	OwnerAt       int64
	ApprovedAt    int64

	// Last freeze, kept visible while frozen.
	RejectedBy   address
	RejectReason string
	RejectedAt   int64
	Rejections   int

	// Immutable snapshots of every frozen revision, oldest first.
	History []RevisionRecord
}

var (
	projects   []*Project
	milestones []*Milestone
)

// caller returns the immediate caller and enforces a direct user call.
func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("termin: only direct user calls are accepted")
	}
	return prev.Address()
}

func checkText(field, value string, min, max int) string {
	value = strings.TrimSpace(value)
	if len(value) < min || len(value) > max {
		panic("termin: " + field + " length out of bounds")
	}
	return value
}

// checkHash requires exactly "sha256:" followed by 64 hex characters —
// a real SHA-256 digest, not a free-form label with the right prefix.
func checkHash(field, value string) string {
	value = strings.TrimSpace(value)
	if len(value) != len("sha256:")+64 || !strings.HasPrefix(value, "sha256:") {
		panic("termin: " + field + " must be sha256: plus 64 hex characters")
	}
	for _, r := range value[len("sha256:"):] {
		isDigit := r >= '0' && r <= '9'
		isLower := r >= 'a' && r <= 'f'
		isUpper := r >= 'A' && r <= 'F'
		if !isDigit && !isLower && !isUpper {
			panic("termin: " + field + " must be sha256: plus 64 hex characters")
		}
	}
	return value
}

func mustProject(id int) *Project {
	if id < 0 || id >= len(projects) {
		panic("termin: project not found")
	}
	return projects[id]
}

func mustMilestone(id int) *Milestone {
	if id < 0 || id >= len(milestones) {
		panic("termin: milestone not found")
	}
	return milestones[id]
}

// CreateProject registers a project with its three human parties and an
// optional agent attester ("" for none). The caller must be one of the three
// humans, all three must be distinct, and a registered attester must be a
// fourth distinct address: nobody certifies, or attests to, their own work.
func CreateProject(cur realm, name, location string, owner, architect, contractor, attester address) int {
	who := caller(cur)
	name = checkText("name", name, 3, maxNameLen)
	location = checkText("location", location, 0, maxNameLen)
	if owner == "" || architect == "" || contractor == "" {
		panic("termin: all three party addresses are required")
	}
	if owner == architect || owner == contractor || architect == contractor {
		panic("termin: owner, architect and contractor must be distinct")
	}
	if attester != "" && (attester == owner || attester == architect || attester == contractor) {
		panic("termin: attester must be distinct from the three parties")
	}
	if who != owner && who != architect && who != contractor {
		panic("termin: creator must be one of the three parties")
	}
	p := &Project{
		ID:         len(projects),
		Name:       name,
		Location:   location,
		Owner:      owner,
		Architect:  architect,
		Contractor: contractor,
		Attester:   attester,
		CreatedBy:  who,
		CreatedAt:  runtime.ChainHeight(),
	}
	projects = append(projects, p)
	return p.ID
}

// AddMilestone adds a weighted milestone and locks its spec checklist hash.
// Only the architect or the owner may define scope; the contractor cannot
// invent work to certify. The checklist hash is fixed here forever — there
// is deliberately no function to edit it. Weights may not exceed 10000 bps.
// Scope locks for the whole project once the first human approval is
// recorded: no milestone may be added after certification has begun, so
// "checklist locked before work starts" holds for every milestone, and
// each milestone stores the height at which its scope was locked.
func AddMilestone(cur realm, projectID int, title, detail string, weightBps int, checklistHash string) int {
	who := caller(cur)
	p := mustProject(projectID)
	if who != p.Architect && who != p.Owner {
		panic("termin: only architect or owner can add milestones")
	}
	title = checkText("title", title, 3, maxNameLen)
	detail = checkText("detail", detail, 0, maxDetailLen)
	checklistHash = checkHash("checklistHash", checklistHash)
	if weightBps <= 0 || weightBps > fullWeight {
		panic("termin: weightBps must be in 1..10000")
	}
	if p.PlannedBps+weightBps > fullWeight {
		panic("termin: milestone weights exceed 10000 bps for this project")
	}
	for _, id := range p.MilestoneIDs {
		other := milestones[id]
		if other.ArchitectOK || other.OwnerOK || other.Status == StatusApproved {
			panic("termin: scope is locked — no milestone may be added after the first approval")
		}
	}
	m := &Milestone{
		ID:            len(milestones),
		ProjectID:     projectID,
		Title:         title,
		Detail:        detail,
		WeightBps:     weightBps,
		Status:        StatusPlanned,
		CreatedAt:     runtime.ChainHeight(),
		ChecklistHash: checklistHash,
	}
	milestones = append(milestones, m)
	p.MilestoneIDs = append(p.MilestoneIDs, m.ID)
	p.PlannedBps += weightBps
	return m.ID
}

// SubmitEvidence records the contractor's evidence for a milestone. The
// submitted checklist hash must equal the hash locked at AddMilestone —
// evidence answering a different spec aborts. Resubmitting is only possible
// after a dispute freeze, and the new revision hash-chains the frozen one;
// the frozen snapshot itself is never touched.
func SubmitEvidence(cur realm, milestoneID int, evidenceHash, evidenceURL, note, checklistHash string) int {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if who != p.Contractor {
		panic("termin: only the contractor can submit evidence")
	}
	if m.Status != StatusPlanned && m.Status != StatusFrozen {
		panic("termin: milestone is not awaiting evidence (status: " + m.Status + ")")
	}
	evidenceHash = checkHash("evidenceHash", evidenceHash)
	checklistHash = checkHash("checklistHash", checklistHash)
	if checklistHash != m.ChecklistHash {
		panic("termin: checklist hash mismatch — evidence must answer the locked spec checklist")
	}
	evidenceURL = checkText("evidenceURL", evidenceURL, 8, maxURLLen)
	if !strings.HasPrefix(evidenceURL, "https://") && !strings.HasPrefix(evidenceURL, "http://") {
		panic("termin: evidenceURL must be an http(s) URL")
	}
	if strings.ContainsAny(evidenceURL, " \t\n\r") {
		panic("termin: evidenceURL must not contain whitespace")
	}
	note = checkText("note", note, 0, maxNoteLen)

	m.PrevHash = m.EvidenceHash
	m.EvidenceHash = evidenceHash
	m.EvidenceURL = evidenceURL
	m.EvidenceNote = note
	m.SubmittedChecklistHash = checklistHash
	m.Revision++
	m.SubmittedAt = runtime.ChainHeight()
	m.Status = StatusSubmitted
	// A new revision needs a fresh attestation and two-key sign-off.
	// The frozen revision's record stays untouched in History.
	m.AttestVerdict, m.AttestNote, m.AttestAt = "", "", 0
	m.ArchitectOK, m.OwnerOK = false, false
	m.ArchitectNote, m.OwnerNote = "", ""
	m.ArchitectAt, m.OwnerAt = 0, 0
	return m.Revision
}

// Attest records the registered agent attester's verdict on the current
// evidence revision. Only the project's attester address may call it, only
// while the milestone is in review, only once per revision, and only before
// any human sign-off — the agent attests first, humans decide after.
// Attestation is not approval: both human sign-offs are still required.
func Attest(cur realm, milestoneID int, verdict, note string) string {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if p.Attester == "" {
		panic("termin: this project has no registered attester")
	}
	if who != p.Attester {
		panic("termin: only the registered agent attester can attest")
	}
	if m.Status != StatusSubmitted {
		panic("termin: milestone is not awaiting review (status: " + m.Status + ")")
	}
	if m.AttestVerdict != "" {
		panic("termin: this revision already has an attestation")
	}
	if m.ArchitectOK || m.OwnerOK {
		panic("termin: attestation must precede human sign-off")
	}
	verdict = checkText("verdict", verdict, 3, 16)
	if verdict != VerdictPass && verdict != VerdictConcern && verdict != VerdictFail {
		panic("termin: verdict must be pass, concern or fail")
	}
	note = checkText("note", note, 0, maxNoteLen)
	m.AttestVerdict, m.AttestNote, m.AttestAt = verdict, note, runtime.ChainHeight()
	return m.AttestVerdict
}

// Approve records one of the two required human sign-offs, locked for this
// revision once recorded. The milestone becomes approved only when both
// architect and owner have approved the same revision. When the project
// registered an agent attester, the current revision must have been
// attested first — humans may overrule a verdict, but they may not skip
// it. Projects without an attester keep the two-human flow. Returns status.
func Approve(cur realm, milestoneID int, note string) string {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if m.Status != StatusSubmitted {
		panic("termin: milestone is not awaiting review (status: " + m.Status + ")")
	}
	if p.Attester != "" && m.AttestVerdict == "" {
		panic("termin: agent attestation required before human sign-off")
	}
	note = checkText("note", note, 0, maxNoteLen)
	switch who {
	case p.Architect:
		if m.ArchitectOK {
			panic("termin: architect already approved this revision")
		}
		m.ArchitectOK, m.ArchitectNote, m.ArchitectAt = true, note, runtime.ChainHeight()
	case p.Owner:
		if m.OwnerOK {
			panic("termin: owner already approved this revision")
		}
		m.OwnerOK, m.OwnerNote, m.OwnerAt = true, note, runtime.ChainHeight()
	default:
		panic("termin: only architect or owner can approve")
	}
	if m.ArchitectOK && m.OwnerOK {
		m.Status = StatusApproved
		m.ApprovedAt = runtime.ChainHeight()
	}
	return m.Status
}

// Reject freezes a disputed milestone. Either human reviewer can reject a
// submitted revision with a public reason; the revision's evidence,
// sign-offs and attestation are snapshotted into immutable History and the
// milestone stays frozen until the contractor submits a new revision.
// Approved milestones are final and cannot be frozen retroactively.
func Reject(cur realm, milestoneID int, reason string) string {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if who != p.Architect && who != p.Owner {
		panic("termin: only architect or owner can reject")
	}
	if m.Status != StatusSubmitted {
		panic("termin: milestone is not awaiting review (status: " + m.Status + ")")
	}
	reason = checkText("reason", reason, 3, maxNoteLen)
	now := runtime.ChainHeight()
	m.History = append(m.History, RevisionRecord{
		Revision:      m.Revision,
		EvidenceHash:  m.EvidenceHash,
		EvidenceURL:   m.EvidenceURL,
		EvidenceNote:  m.EvidenceNote,
		PrevHash:      m.PrevHash,
		ChecklistHash: m.SubmittedChecklistHash,
		SubmittedAt:   m.SubmittedAt,
		ArchitectOK:   m.ArchitectOK,
		ArchitectNote: m.ArchitectNote,
		ArchitectAt:   m.ArchitectAt,
		OwnerOK:       m.OwnerOK,
		OwnerNote:     m.OwnerNote,
		OwnerAt:       m.OwnerAt,
		AttestVerdict: m.AttestVerdict,
		AttestNote:    m.AttestNote,
		AttestAt:      m.AttestAt,
		RejectedBy:    who,
		RejectReason:  reason,
		RejectedAt:    now,
	})
	m.Status = StatusFrozen
	m.RejectedBy = who
	m.RejectReason = reason
	m.RejectedAt = now
	m.Rejections++
	// Current-revision sign-offs/attestation stay readable while frozen;
	// they are only reset when a new revision is submitted.
	return m.Status
}

// --- Read-only views (free queries, no transaction needed) ---

func ProjectCount() int { return len(projects) }

func MilestoneCount() int { return len(milestones) }

// ProgressBps is the certified-complete share of a project: the summed
// weights of approved milestones, in basis points.
func ProgressBps(projectID int) int {
	p := mustProject(projectID)
	total := 0
	for _, id := range p.MilestoneIDs {
		if milestones[id].Status == StatusApproved {
			total += milestones[id].WeightBps
		}
	}
	return total
}

// MilestoneStatus returns the lifecycle state of one milestone:
// planned / submitted / approved / frozen.
func MilestoneStatus(milestoneID int) string {
	return mustMilestone(milestoneID).Status
}

// ChecklistHashOf returns the spec checklist hash locked for a milestone.
func ChecklistHashOf(milestoneID int) string {
	return mustMilestone(milestoneID).ChecklistHash
}

// AttestationOf returns the current revision's attester verdict ("" if none).
func AttestationOf(milestoneID int) string {
	return mustMilestone(milestoneID).AttestVerdict
}

// FrozenRevisions returns how many revisions of a milestone are frozen in
// its immutable dispute history.
func FrozenRevisions(milestoneID int) int {
	return len(mustMilestone(milestoneID).History)
}

// --- Render: the public board ---

// esc neutralizes user text for the markdown board: table pipes, raw
// HTML angle brackets, and markdown link/image/emphasis/code syntax, so
// a project name like "[click](https://evil.example)" renders as plain
// text, never as a clickable link injected into the realm page.
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '|':
			b.WriteString("\\|")
		case '\n', '\r':
			b.WriteString(" ")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '\\', '[', ']', '(', ')', '`', '*', '_':
			b.WriteString("\\")
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// escURL percent-encodes every character that could break out of a
// markdown link target "[bundle](<url>)": a URL containing ")" or
// "[text](...)" can no longer terminate the link or inject a second one.
func escURL(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case ' ':
			b.WriteString("%20")
		case '(':
			b.WriteString("%28")
		case ')':
			b.WriteString("%29")
		case '[':
			b.WriteString("%5B")
		case ']':
			b.WriteString("%5D")
		case '<':
			b.WriteString("%3C")
		case '>':
			b.WriteString("%3E")
		case '"':
			b.WriteString("%22")
		case '\'':
			b.WriteString("%27")
		case '`':
			b.WriteString("%60")
		case '\\':
			b.WriteString("%5C")
		case '|':
			b.WriteString("%7C")
		case '\n', '\r', '\t':
			// dropped: control whitespace never belongs in a link target
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func shortHash(h string) string {
	if len(h) <= 24 {
		return h
	}
	return h[:20] + "…" + h[len(h)-6:]
}

func pct(bps int) string {
	return strconv.Itoa(bps/100) + "." + strconv.Itoa((bps%100)/10) + "%"
}

func bar(bps int) string {
	filled := bps * 20 / fullWeight
	out := ""
	for i := 0; i < 20; i++ {
		if i < filled {
			out += "█"
		} else {
			out += "░"
		}
	}
	return out
}

func statusMark(m *Milestone) string {
	switch m.Status {
	case StatusApproved:
		return "✅ approved"
	case StatusSubmitted:
		return "🕐 in review"
	case StatusFrozen:
		return "🧊 frozen (dispute)"
	default:
		return "▫️ planned"
	}
}

func verdictMark(v string) string {
	switch v {
	case VerdictPass:
		return "🤖 agent attestation: PASS"
	case VerdictConcern:
		return "🤖 agent attestation: CONCERN"
	case VerdictFail:
		return "🤖 agent attestation: FAIL"
	default:
		return ""
	}
}

// Render serves the public board. Render("") lists every project;
// Render("project/<id>") shows one project with its milestones, locked
// checklists, attestations, sign-offs and frozen dispute history.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "project/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "project/"))
		if err != nil || id < 0 || id >= len(projects) {
			return "# Termin\n\nProject not found. [← all projects]()\n"
		}
		return renderProject(projects[id])
	}
	return renderBoard()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🏗️ Termin — termin tiga tanda tangan\n\n")
	b.WriteString("A construction milestone counts as done only with three signatures on the same " +
		"locked spec: the contractor's hashed evidence against a **checklist locked before work " +
		"starts**, an **agent attestation** that must be recorded before any human sign-off " +
		"when an attester is registered, and **both** the " +
		"architect and the owner signing off. A rejection **freezes** the disputed revision " +
		"forever — it can only be answered by a new revision, never edited away. " +
		"No funds are held by this realm — it certifies work, it does not custody money.\n\n")
	if len(projects) == 0 {
		b.WriteString("_No projects yet. Create the first one with `CreateProject`._\n")
		return b.String()
	}
	b.WriteString("| # | Project | Location | Certified progress | Milestones |\n")
	b.WriteString("|---|---------|----------|--------------------|------------|\n")
	for _, p := range projects {
		approved := 0
		for _, id := range p.MilestoneIDs {
			if milestones[id].Status == StatusApproved {
				approved++
			}
		}
		b.WriteString("| " + strconv.Itoa(p.ID) +
			" | [" + esc(p.Name) + "](:project/" + strconv.Itoa(p.ID) + ")" +
			" | " + esc(p.Location) +
			" | " + bar(ProgressBps(p.ID)) + " " + pct(ProgressBps(p.ID)) +
			" | " + strconv.Itoa(approved) + "/" + strconv.Itoa(len(p.MilestoneIDs)) + " approved |\n")
	}
	b.WriteString("\n_Open a project for its milestone board, locked checklists, attestations and sign-offs._\n")
	return b.String()
}

func renderProject(p *Project) string {
	var b strings.Builder
	b.WriteString("# 🏗️ Termin — " + esc(p.Name) + "\n\n")
	if p.Location != "" {
		b.WriteString("📍 " + esc(p.Location) + "  \n")
	}
	b.WriteString("Certified progress: **" + pct(ProgressBps(p.ID)) + "** " + bar(ProgressBps(p.ID)) +
		"  (planned scope " + pct(p.PlannedBps) + ")\n\n")
	b.WriteString("| Role | Address |\n|------|---------|\n")
	b.WriteString("| Owner | `" + string(p.Owner) + "` |\n")
	b.WriteString("| Architect | `" + string(p.Architect) + "` |\n")
	b.WriteString("| Contractor | `" + string(p.Contractor) + "` |\n")
	if p.Attester != "" {
		b.WriteString("| Agent attester | `" + string(p.Attester) + "` |\n")
	}
	b.WriteString("\n")

	if len(p.MilestoneIDs) == 0 {
		b.WriteString("_No milestones yet._\n")
		return b.String()
	}
	for _, id := range p.MilestoneIDs {
		m := milestones[id]
		b.WriteString("## " + statusMark(m) + " — " + esc(m.Title) + " (" + pct(m.WeightBps) + ")\n\n")
		if m.Detail != "" {
			b.WriteString(esc(m.Detail) + "\n\n")
		}
		b.WriteString("- 🔒 Locked spec checklist `" + esc(shortHash(m.ChecklistHash)) +
			"` · scope locked at height " + strconv.FormatInt(m.CreatedAt, 10))
		if m.Revision > 0 {
			if m.SubmittedChecklistHash == m.ChecklistHash {
				b.WriteString(" · submitted evidence answers this checklist ✓ match")
			} else {
				b.WriteString(" · submitted checklist ✗ MISMATCH")
			}
		}
		b.WriteString("\n")
		if m.Revision > 0 {
			b.WriteString("- Evidence rev " + strconv.Itoa(m.Revision) +
				" · hash `" + esc(shortHash(m.EvidenceHash)) + "` · [bundle](" + escURL(m.EvidenceURL) + ")" +
				" · submitted at height " + strconv.FormatInt(m.SubmittedAt, 10) + "\n")
			if m.PrevHash != "" {
				b.WriteString("- Replaces frozen hash `" + esc(shortHash(m.PrevHash)) + "`\n")
			}
			if m.EvidenceNote != "" {
				b.WriteString("- Contractor note: " + esc(m.EvidenceNote) + "\n")
			}
		}
		if m.AttestVerdict != "" {
			b.WriteString("- " + verdictMark(m.AttestVerdict) + " at height " +
				strconv.FormatInt(m.AttestAt, 10))
			if m.AttestNote != "" {
				b.WriteString(" — " + esc(m.AttestNote))
			}
			b.WriteString("\n")
		}
		if m.ArchitectOK {
			b.WriteString("- Architect sign-off ✓ height " + strconv.FormatInt(m.ArchitectAt, 10))
			if m.ArchitectNote != "" {
				b.WriteString(" — " + esc(m.ArchitectNote))
			}
			b.WriteString("\n")
		}
		if m.OwnerOK {
			b.WriteString("- Owner sign-off ✓ height " + strconv.FormatInt(m.OwnerAt, 10))
			if m.OwnerNote != "" {
				b.WriteString(" — " + esc(m.OwnerNote))
			}
			b.WriteString("\n")
		}
		if m.Status == StatusFrozen {
			b.WriteString("- 🧊 **Frozen in dispute** by `" + shortAddr(m.RejectedBy) + "` at height " +
				strconv.FormatInt(m.RejectedAt, 10) + ": " + esc(m.RejectReason) +
				" — this revision is immutable; only a new contractor revision can move forward.\n")
		}
		if m.Status == StatusApproved {
			b.WriteString("- **Certified complete** at height " + strconv.FormatInt(m.ApprovedAt, 10) + "\n")
		}
		for _, h := range m.History {
			b.WriteString("- 📜 Frozen rev " + strconv.Itoa(h.Revision) +
				" · evidence `" + esc(shortHash(h.EvidenceHash)) + "`" +
				" · checklist `" + esc(shortHash(h.ChecklistHash)) + "`")
			if h.EvidenceURL != "" {
				b.WriteString(" · [frozen bundle](" + escURL(h.EvidenceURL) + ")")
			}
			if h.EvidenceNote != "" {
				b.WriteString(" · contractor note: " + esc(h.EvidenceNote))
			}
			if h.AttestVerdict != "" {
				b.WriteString(" · agent verdict " + h.AttestVerdict)
				if h.AttestNote != "" {
					b.WriteString(" (" + esc(h.AttestNote) + ")")
				}
			}
			if h.ArchitectOK {
				b.WriteString(" · architect had signed off")
				if h.ArchitectNote != "" {
					b.WriteString(" (" + esc(h.ArchitectNote) + ")")
				}
			}
			if h.OwnerOK {
				b.WriteString(" · owner had signed off")
				if h.OwnerNote != "" {
					b.WriteString(" (" + esc(h.OwnerNote) + ")")
				}
			}
			b.WriteString(" · frozen by `" + shortAddr(h.RejectedBy) + "` at height " +
				strconv.FormatInt(h.RejectedAt, 10) + ": " + esc(h.RejectReason) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[← all projects]()\n")
	return b.String()
}
