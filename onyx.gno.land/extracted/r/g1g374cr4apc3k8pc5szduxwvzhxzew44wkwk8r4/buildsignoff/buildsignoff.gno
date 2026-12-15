// Package buildsignoff is a construction milestone sign-off ledger.
//
// A building project is run by three parties who do not fully trust each
// other's paperwork: the owner who pays, the architect who certifies the
// work, and the contractor who builds it. In practice the evidence for a
// finished milestone (photos, test reports, drawings) travels over chat and
// email, approvals are ambiguous, and a rejected submission can quietly be
// replaced as if the first attempt never happened.
//
// BuildSignoff puts that workflow on-chain without ever holding money:
//
//   - A project names exactly one owner, one architect and one contractor.
//   - Milestones carry a weight in basis points (10000 = the whole job), so
//     weighted progress is computed by the realm, not claimed by a party.
//   - The contractor submits evidence as a content hash + URL. Every
//     resubmission after a rejection increments a revision counter and
//     records the hash it replaces, forming a tamper-evident revision chain.
//   - A milestone is approved only when BOTH the architect and the owner
//     have signed off, in any order. Either of them can reject it with a
//     reason, which sends it back to the contractor for a new revision.
//   - Render publishes a public board: anyone can audit who approved what,
//     at which block height, and how much of the job is certified complete.
//
// Authorization uses the immediate caller (cur.Previous()), never the
// transaction origin, and every mutating call must be a direct user call, so
// a hostile realm cannot act on behalf of a party who merely signed a call
// somewhere else.
package buildsignoff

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
	StatusRejected  = "rejected"
)

// Input bounds keep Render output and storage predictable.
const (
	maxNameLen   = 96
	maxDetailLen = 280
	maxHashLen   = 128
	minHashLen   = 16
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
	CreatedBy    address
	CreatedAt    int64 // block height
	MilestoneIDs []int
	PlannedBps   int // sum of milestone weights, never above fullWeight
}

type Milestone struct {
	ID        int
	ProjectID int
	Title     string
	Detail    string
	WeightBps int
	Status    string

	// Evidence, as last submitted by the contractor.
	EvidenceHash string
	EvidenceURL  string
	EvidenceNote string
	Revision     int    // 0 = never submitted, 1 = first submission, ...
	PrevHash     string // hash replaced by the current revision ("" for rev 1)
	SubmittedAt  int64

	// Two-key sign-off.
	ArchitectOK   bool
	ArchitectNote string
	ArchitectAt   int64
	OwnerOK       bool
	OwnerNote     string
	OwnerAt       int64
	ApprovedAt    int64

	// Last rejection, kept visible until a new revision is submitted.
	RejectedBy   address
	RejectReason string
	RejectedAt   int64
	Rejections   int
}

var (
	projects   []*Project
	milestones []*Milestone
)

// caller returns the immediate caller and enforces a direct user call.
func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("buildsignoff: only direct user calls are accepted")
	}
	return prev.Address()
}

func checkText(field, value string, min, max int) string {
	value = strings.TrimSpace(value)
	if len(value) < min || len(value) > max {
		panic("buildsignoff: " + field + " length out of bounds")
	}
	return value
}

func mustProject(id int) *Project {
	if id < 0 || id >= len(projects) {
		panic("buildsignoff: project not found")
	}
	return projects[id]
}

func mustMilestone(id int) *Milestone {
	if id < 0 || id >= len(milestones) {
		panic("buildsignoff: milestone not found")
	}
	return milestones[id]
}

// CreateProject registers a project with its three parties. The caller must
// be one of the three, and all three addresses must be distinct: the whole
// point of the ledger is that no party can certify its own work.
func CreateProject(cur realm, name, location string, owner, architect, contractor address) int {
	who := caller(cur)
	name = checkText("name", name, 3, maxNameLen)
	location = checkText("location", location, 0, maxNameLen)
	if owner == "" || architect == "" || contractor == "" {
		panic("buildsignoff: all three party addresses are required")
	}
	if owner == architect || owner == contractor || architect == contractor {
		panic("buildsignoff: owner, architect and contractor must be distinct")
	}
	if who != owner && who != architect && who != contractor {
		panic("buildsignoff: creator must be one of the three parties")
	}
	p := &Project{
		ID:         len(projects),
		Name:       name,
		Location:   location,
		Owner:      owner,
		Architect:  architect,
		Contractor: contractor,
		CreatedBy:  who,
		CreatedAt:  runtime.ChainHeight(),
	}
	projects = append(projects, p)
	return p.ID
}

// AddMilestone adds a weighted milestone to a project. Only the architect or
// the owner may define the scope; the contractor cannot invent work to
// certify. Weights across a project may not exceed 10000 bps.
func AddMilestone(cur realm, projectID int, title, detail string, weightBps int) int {
	who := caller(cur)
	p := mustProject(projectID)
	if who != p.Architect && who != p.Owner {
		panic("buildsignoff: only architect or owner can add milestones")
	}
	title = checkText("title", title, 3, maxNameLen)
	detail = checkText("detail", detail, 0, maxDetailLen)
	if weightBps <= 0 || weightBps > fullWeight {
		panic("buildsignoff: weightBps must be in 1..10000")
	}
	if p.PlannedBps+weightBps > fullWeight {
		panic("buildsignoff: milestone weights exceed 10000 bps for this project")
	}
	m := &Milestone{
		ID:        len(milestones),
		ProjectID: projectID,
		Title:     title,
		Detail:    detail,
		WeightBps: weightBps,
		Status:    StatusPlanned,
	}
	milestones = append(milestones, m)
	p.MilestoneIDs = append(p.MilestoneIDs, m.ID)
	p.PlannedBps += weightBps
	return m.ID
}

// SubmitEvidence records the contractor's evidence for a milestone: a content
// hash of the evidence bundle (photos, reports, drawings) plus a URL where
// reviewers can fetch it. Resubmitting after a rejection bumps the revision
// and chains the replaced hash, so earlier attempts stay auditable.
func SubmitEvidence(cur realm, milestoneID int, evidenceHash, evidenceURL, note string) int {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if who != p.Contractor {
		panic("buildsignoff: only the contractor can submit evidence")
	}
	if m.Status != StatusPlanned && m.Status != StatusRejected {
		panic("buildsignoff: milestone is not awaiting evidence (status: " + m.Status + ")")
	}
	evidenceHash = checkText("evidenceHash", evidenceHash, minHashLen, maxHashLen)
	evidenceURL = checkText("evidenceURL", evidenceURL, 8, maxURLLen)
	if !strings.HasPrefix(evidenceURL, "https://") && !strings.HasPrefix(evidenceURL, "http://") {
		panic("buildsignoff: evidenceURL must be an http(s) URL")
	}
	note = checkText("note", note, 0, maxNoteLen)

	m.PrevHash = m.EvidenceHash
	m.EvidenceHash = evidenceHash
	m.EvidenceURL = evidenceURL
	m.EvidenceNote = note
	m.Revision++
	m.SubmittedAt = runtime.ChainHeight()
	m.Status = StatusSubmitted
	// A new revision needs a fresh two-key sign-off.
	m.ArchitectOK, m.OwnerOK = false, false
	m.ArchitectNote, m.OwnerNote = "", ""
	m.ArchitectAt, m.OwnerAt = 0, 0
	return m.Revision
}

// Approve records one of the two required sign-offs. The milestone becomes
// approved only when both architect and owner have approved the same
// revision. Returns the milestone status after this call.
func Approve(cur realm, milestoneID int, note string) string {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if m.Status != StatusSubmitted {
		panic("buildsignoff: milestone is not awaiting review (status: " + m.Status + ")")
	}
	note = checkText("note", note, 0, maxNoteLen)
	switch who {
	case p.Architect:
		if m.ArchitectOK {
			panic("buildsignoff: architect already approved this revision")
		}
		m.ArchitectOK, m.ArchitectNote, m.ArchitectAt = true, note, runtime.ChainHeight()
	case p.Owner:
		if m.OwnerOK {
			panic("buildsignoff: owner already approved this revision")
		}
		m.OwnerOK, m.OwnerNote, m.OwnerAt = true, note, runtime.ChainHeight()
	default:
		panic("buildsignoff: only architect or owner can approve")
	}
	if m.ArchitectOK && m.OwnerOK {
		m.Status = StatusApproved
		m.ApprovedAt = runtime.ChainHeight()
	}
	return m.Status
}

// Reject sends a submitted milestone back to the contractor with a reason.
// Either reviewer can reject; the reason and the rejected revision stay on
// the public record.
func Reject(cur realm, milestoneID int, reason string) string {
	who := caller(cur)
	m := mustMilestone(milestoneID)
	p := mustProject(m.ProjectID)
	if who != p.Architect && who != p.Owner {
		panic("buildsignoff: only architect or owner can reject")
	}
	if m.Status != StatusSubmitted {
		panic("buildsignoff: milestone is not awaiting review (status: " + m.Status + ")")
	}
	reason = checkText("reason", reason, 3, maxNoteLen)
	m.Status = StatusRejected
	m.RejectedBy = who
	m.RejectReason = reason
	m.RejectedAt = runtime.ChainHeight()
	m.Rejections++
	m.ArchitectOK, m.OwnerOK = false, false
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

// MilestoneStatus returns the lifecycle state of one milestone.
func MilestoneStatus(milestoneID int) string {
	return mustMilestone(milestoneID).Status
}

// --- Render: the public board ---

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
	case StatusRejected:
		return "↩️ rejected"
	default:
		return "▫️ planned"
	}
}

// Render serves the public board. Render("") lists every project;
// Render("project/<id>") shows one project with its milestones, evidence and
// sign-offs.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "project/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "project/"))
		if err != nil || id < 0 || id >= len(projects) {
			return "# BuildSignoff\n\nProject not found. [← all projects]()\n"
		}
		return renderProject(projects[id])
	}
	return renderBoard()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🏗️ BuildSignoff — construction milestone sign-off ledger\n\n")
	b.WriteString("Three parties, one public record: the contractor submits hashed evidence, " +
		"and a milestone counts as done only when **both** the architect and the owner sign off. " +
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
	b.WriteString("\n_Open a project for its milestone board, evidence hashes and sign-offs._\n")
	return b.String()
}

func renderProject(p *Project) string {
	var b strings.Builder
	b.WriteString("# 🏗️ " + esc(p.Name) + "\n\n")
	if p.Location != "" {
		b.WriteString("📍 " + esc(p.Location) + "  \n")
	}
	b.WriteString("Certified progress: **" + pct(ProgressBps(p.ID)) + "** " + bar(ProgressBps(p.ID)) +
		"  (planned scope " + pct(p.PlannedBps) + ")\n\n")
	b.WriteString("| Role | Address |\n|------|---------|\n")
	b.WriteString("| Owner | `" + string(p.Owner) + "` |\n")
	b.WriteString("| Architect | `" + string(p.Architect) + "` |\n")
	b.WriteString("| Contractor | `" + string(p.Contractor) + "` |\n\n")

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
		if m.Revision > 0 {
			b.WriteString("- Evidence rev " + strconv.Itoa(m.Revision) +
				" · hash `" + esc(m.EvidenceHash) + "` · [bundle](" + m.EvidenceURL + ")" +
				" · submitted at height " + strconv.FormatInt(m.SubmittedAt, 10) + "\n")
			if m.PrevHash != "" {
				b.WriteString("- Replaces rejected hash `" + esc(m.PrevHash) + "`\n")
			}
			if m.EvidenceNote != "" {
				b.WriteString("- Contractor note: " + esc(m.EvidenceNote) + "\n")
			}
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
		if m.Status == StatusRejected {
			b.WriteString("- Rejected by `" + shortAddr(m.RejectedBy) + "` at height " +
				strconv.FormatInt(m.RejectedAt, 10) + ": " + esc(m.RejectReason) + "\n")
		}
		if m.Status == StatusApproved {
			b.WriteString("- **Certified complete** at height " + strconv.FormatInt(m.ApprovedAt, 10) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[← all projects]()\n")
	return b.String()
}
