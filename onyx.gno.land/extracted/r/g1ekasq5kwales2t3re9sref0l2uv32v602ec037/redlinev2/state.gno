package redlinev2

import (
	"strings"
	"time"
)

// Redline is an on-chain collaborative document.
// Anyone may propose a replacement for the current revision. A fixed roster of
// maintainers votes. When the approval threshold is reached and the base revision
// is still current, a maintainer merges the proposal and the revision advances.
//
// Every sentence this realm renders comes from the same function that decides
// whether an action is allowed.

const (
	DefaultTitle = "Untitled document"

	StateOpen     = "Open"
	StateMerged   = "Merged"
	StateRejected = "Rejected"

	ReasonBaseSuperseded = "BASE_SUPERSEDED"
	ReasonNoApprovals    = "APPROVALS_NOT_REACHED"

	VerdictReady    = "ready"
	VerdictBlocked  = "blocked"
	VerdictRejected = "rejected"
)

type Maintainer struct {
	Addr  address
	Alias string
}

type Revision struct {
	Number        int
	Body          string
	Applied       int64
	By            address
	ByAlias       string
	Action        string
	FromProposal  int
	ProposedBy    address
	ProposedAlias string
}

type Vote struct {
	Voter address
	Alias string
	At    int64
}

type Proposal struct {
	ID          int
	BaseRev     int
	Body        string
	Author      address
	AuthorAlias string
	Created     int64
	State       string
	Votes       []Vote

	ClosedAt      int64
	Reason        string
	ClosedRev     int
	ClosedFrom    int
	ClosedFromRev int
}

type Document struct {
	Title       string
	Maintainers []Maintainer
	Threshold   int
	Revisions   []Revision
	Proposals   []Proposal
	NextPropID  int
}

var doc Document

func init() {
	doc = Document{Title: DefaultTitle, Threshold: 2, NextPropID: 1}
}

// ---------------------------------------------------------------- helpers

func isMaintainer(a address) bool {
	for _, m := range doc.Maintainers {
		if m.Addr == a {
			return true
		}
	}
	return false
}

func aliasOf(a address) string {
	for _, m := range doc.Maintainers {
		if m.Alias != "" && m.Addr == a {
			return m.Alias
		}
	}
	s := a.String()
	if len(s) > 10 {
		return s[:6] + ".." + s[len(s)-4:]
	}
	return s
}

func headRevision() (Revision, bool) {
	if len(doc.Revisions) == 0 {
		return Revision{}, false
	}
	return doc.Revisions[len(doc.Revisions)-1], true
}

func findProposal(id int) (Proposal, bool) {
	for _, p := range doc.Proposals {
		if p.ID == id {
			return p, true
		}
	}
	return Proposal{}, false
}

func findRevision(n int) (Revision, bool) {
	for _, r := range doc.Revisions {
		if r.Number == n {
			return r, true
		}
	}
	return Revision{}, false
}

func pendingNames(p Proposal) []string {
	var out []string
	for _, m := range doc.Maintainers {
		voted := false
		for _, v := range p.Votes {
			if v.Voter == m.Addr {
				voted = true
				break
			}
		}
		if !voted {
			out = append(out, m.Alias)
		}
	}
	return out
}

// fence returns a backtick run longer than any run inside s, so document text
// can never close the fence early and impersonate page chrome.
func fence(s string) string {
	longest, run := 0, 0
	for _, r := range s {
		if r == '`' {
			run++
			if run > longest {
				longest = run
			}
		} else {
			run = 0
		}
	}
	n := longest + 1
	if n < 3 {
		n = 3
	}
	return strings.Repeat("`", n)
}

// cell escapes a value for use inside a Markdown table cell.
func cell(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\r", "")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}

// ----------------------------------------------------------------- writes

// Create publishes revision 1. The first caller becomes maintainer "creator".
func Create(cur realm, title, body string) {
	if len(doc.Revisions) != 0 {
		panic("redline: document already exists")
	}
	if strings.TrimSpace(body) == "" {
		panic("redline: body is empty")
	}
	caller := cur.Previous().Address()
	if strings.TrimSpace(title) != "" {
		doc.Title = title
	}
	doc.Maintainers = []Maintainer{{Addr: caller, Alias: "creator"}}
	// One maintainer means the threshold must be one, or no merge could ever pass.
	doc.Threshold = 1
	doc.Revisions = []Revision{{
		Number: 1, Body: body, Applied: time.Now().Unix(),
		By: caller, ByAlias: "creator", Action: "Create",
	}}
}

// SetTitle renames the document. Maintainer only.
func SetTitle(cur realm, title string) {
	if !isMaintainer(cur.Previous().Address()) {
		panic("redline: caller is not a maintainer")
	}
	if strings.TrimSpace(title) == "" {
		panic("redline: title is empty")
	}
	doc.Title = title
}

// AddMaintainer appends one account to the roster. Maintainer only.
func AddMaintainer(cur realm, addr address, alias string) {
	if !isMaintainer(cur.Previous().Address()) {
		panic("redline: caller is not a maintainer")
	}
	if isMaintainer(addr) {
		panic("redline: already a maintainer")
	}
	if strings.TrimSpace(alias) == "" {
		panic("redline: alias is empty")
	}
	doc.Maintainers = append(doc.Maintainers, Maintainer{Addr: addr, Alias: alias})
}

// SetThreshold changes how many approvals a merge needs.
func SetThreshold(cur realm, n int) {
	if !isMaintainer(cur.Previous().Address()) {
		panic("redline: caller is not a maintainer")
	}
	if n < 1 || n > len(doc.Maintainers) {
		panic("redline: threshold outside roster size")
	}
	doc.Threshold = n
}

// Propose stores a replacement for the current revision. Anyone may call it.
func Propose(cur realm, body string) int {
	head, ok := headRevision()
	if !ok {
		panic("redline: document does not exist")
	}
	if strings.TrimSpace(body) == "" {
		panic("redline: body is empty")
	}
	caller := cur.Previous().Address()
	p := Proposal{
		ID: doc.NextPropID, BaseRev: head.Number, Body: body,
		Author: caller, AuthorAlias: aliasOf(caller),
		Created: time.Now().Unix(), State: StateOpen,
	}
	doc.Proposals = append(doc.Proposals, p)
	doc.NextPropID++
	return p.ID
}

// Approve records one vote from a maintainer on an open proposal.
func Approve(cur realm, id int) {
	caller := cur.Previous().Address()
	if !isMaintainer(caller) {
		panic("redline: caller is not a maintainer")
	}
	idx := -1
	for i := range doc.Proposals {
		if doc.Proposals[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("redline: no such proposal")
	}
	if doc.Proposals[idx].State != StateOpen {
		panic("redline: proposal is not open")
	}
	for _, v := range doc.Proposals[idx].Votes {
		if v.Voter == caller {
			panic("redline: already voted")
		}
	}
	doc.Proposals[idx].Votes = append(doc.Proposals[idx].Votes, Vote{
		Voter: caller, Alias: aliasOf(caller), At: time.Now().Unix(),
	})
}

// Merge applies a ready proposal and advances the revision.
func Merge(cur realm, id int) int {
	caller := cur.Previous().Address()
	if !isMaintainer(caller) {
		panic("redline: caller is not a maintainer")
	}
	idx := -1
	for i := range doc.Proposals {
		if doc.Proposals[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("redline: no such proposal")
	}
	p := doc.Proposals[idx]
	if p.State != StateOpen {
		panic("redline: proposal is not open")
	}
	head, _ := headRevision()
	d := decide(p, head)
	if d.Verdict != VerdictReady {
		panic("redline: " + d.Code)
	}

	next := Revision{
		Number: head.Number + 1, Body: p.Body, Applied: time.Now().Unix(),
		By: caller, ByAlias: aliasOf(caller), Action: "Merge",
		FromProposal: p.ID, ProposedBy: p.Author, ProposedAlias: p.AuthorAlias,
	}
	doc.Revisions = append(doc.Revisions, next)

	doc.Proposals[idx].State = StateMerged
	doc.Proposals[idx].ClosedAt = time.Now().Unix()
	doc.Proposals[idx].ClosedRev = next.Number

	for i := range doc.Proposals {
		if doc.Proposals[i].ID == p.ID || doc.Proposals[i].State != StateOpen {
			continue
		}
		dd := decide(doc.Proposals[i], next)
		if dd.Verdict == VerdictRejected {
			doc.Proposals[i].State = StateRejected
			doc.Proposals[i].ClosedAt = time.Now().Unix()
			doc.Proposals[i].Reason = dd.Code
			doc.Proposals[i].ClosedRev = next.Number
			doc.Proposals[i].ClosedFrom = p.ID
			doc.Proposals[i].ClosedFromRev = next.Number
		}
	}
	return next.Number
}
