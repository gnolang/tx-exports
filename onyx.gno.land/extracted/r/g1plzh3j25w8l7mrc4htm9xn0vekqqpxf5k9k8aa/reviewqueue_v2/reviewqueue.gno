package reviewqueue_v2

import (
	"strings"
)

type Workspace struct {
	ID      int
	Name    string
	Purpose string
	Chair   address
}
type Version struct {
	Round   int
	Summary string
	Kind    string
	Reason  string
}
type Review struct {
	Reviewer address
	Verdict  string
	Reason   string
	Round    int
}
type Event struct {
	Sequence int
	Actor    address
	Action   string
	Detail   string
	Round    int
}
type Proposal struct {
	ID          int
	WorkspaceID int
	Author      address
	Title       string
	Summary     string
	Category    string
	Status      string
	Round       int
	Versions    []Version
	ReviewStart int
	Reviewers   []address
	Reviews     []Review
	History     []Event
}

var spaces []Workspace
var proposals []Proposal

func text(s string, max int) string {
	s = strings.TrimSpace(s)
	if len(s) == 0 || len(s) > max {
		panic("text is empty or exceeds limit")
	}
	for _, ch := range s {
		if ch < 32 && ch != '\n' && ch != '\t' {
			panic("control characters are not allowed")
		}
	}
	return s
}
func space(id int) *Workspace {
	if id < 1 || id > len(spaces) {
		panic("workspace not found")
	}
	return &spaces[id-1]
}
func proposal(id int) *Proposal {
	if id < 1 || id > len(proposals) {
		panic("proposal not found")
	}
	return &proposals[id-1]
}
func record(p *Proposal, actor address, action, detail string) {
	p.History = append(p.History, Event{len(p.History) + 1, actor, action, detail, p.Round})
}
func CreateWorkspace(cur realm, name, purpose string) int {
	name = text(name, 80)
	purpose = text(purpose, 500)
	if len(spaces) >= 1000 {
		panic("workspace capacity reached")
	}
	id := len(spaces) + 1
	spaces = append(spaces, Workspace{id, name, purpose, cur.Previous().Address()})
	return id
}
func Submit(cur realm, workspaceID int, title, summary, category string) int {
	space(workspaceID)
	title = text(title, 120)
	summary = text(summary, 3000)
	category = text(category, 40)
	if len(proposals) >= 10000 {
		panic("proposal capacity reached")
	}
	id := len(proposals) + 1
	actor := cur.Previous().Address()
	p := Proposal{ID: id, WorkspaceID: workspaceID, Author: actor, Title: title, Summary: summary, Category: category, Status: "submitted", Round: 1}
	p.Versions = []Version{Version{1, summary, "submitted", "Original proposal"}}
	record(&p, actor, "submitted", title)
	proposals = append(proposals, p)
	return id
}
func AssignReviewers(cur realm, id int, first, second address) {
	p := proposal(id)
	actor := cur.Previous().Address()
	if actor != space(p.WorkspaceID).Chair {
		panic("only workspace chair may assign")
	}
	if p.Status != "submitted" {
		panic("proposal is not awaiting assignment")
	}
	if first == second || first == p.Author || second == p.Author {
		panic("two distinct non-author reviewers required")
	}
	// Address values must be valid bech32 addresses, not arbitrary strings.
	if !first.IsValid() || !second.IsValid() {
		panic("invalid reviewer address")
	}
	p.Reviewers = []address{first, second}
	p.Status = "reviewing"
	record(p, actor, "reviewers assigned", string(first)+", "+string(second))
}
func SubmitReview(cur realm, id int, verdict, reason string) {
	p := proposal(id)
	actor := cur.Previous().Address()
	if p.Status != "reviewing" {
		panic("proposal is not in review")
	}
	if actor != p.Reviewers[0] && actor != p.Reviewers[1] {
		panic("only an assigned reviewer may review")
	}
	if verdict != "approve" && verdict != "changes" && verdict != "reject" {
		panic("invalid verdict")
	}
	reason = text(reason, 1000)
	for _, r := range p.Reviews[p.ReviewStart:] {
		if r.Round == p.Round && r.Reviewer == actor {
			panic("one review per reviewer per round")
		}
	}
	p.Reviews = append(p.Reviews, Review{actor, verdict, reason, p.Round})
	record(p, actor, "review submitted", verdict+": "+reason)
}
func Finalize(cur realm, id int) {
	p := proposal(id)
	actor := cur.Previous().Address()
	// Anyone may execute the fixed rule once both reviews exist. No chair veto.
	if p.Status != "reviewing" {
		panic("proposal is not in review")
	}
	count := 0
	approves := 0
	rejects := 0
	for _, r := range p.Reviews[p.ReviewStart:] {
		if r.Round == p.Round {
			count++
			if r.Verdict == "approve" {
				approves++
			}
			if r.Verdict == "reject" {
				rejects++
			}
		}
	}
	if count != 2 {
		panic("two reviews required before finalizing")
	}
	p.Status = "changes"
	if approves == 2 {
		p.Status = "approved"
	}
	if rejects == 2 {
		p.Status = "rejected"
	}
	record(p, actor, "decision finalized", p.Status)
}
func Revise(cur realm, id int, summary string) {
	p := proposal(id)
	actor := cur.Previous().Address()
	if actor != p.Author {
		panic("only author may revise")
	}
	if p.Status != "changes" {
		panic("proposal is not awaiting changes")
	}
	summary = text(summary, 3000)
	if p.Round >= 100 {
		panic("round capacity reached")
	}
	p.Summary = summary
	p.Round++
	p.ReviewStart = len(p.Reviews)
	p.Reviewers = nil
	p.Status = "submitted"
	p.Versions = append(p.Versions, Version{p.Round, summary, "revised", "Author revision"})
	record(p, actor, "revision submitted", summary)
}
func Withdraw(cur realm, id int) {
	p := proposal(id)
	actor := cur.Previous().Address()
	if actor != p.Author {
		panic("only author may withdraw")
	}
	if p.Status != "submitted" && p.Status != "changes" && p.Status != "reviewing" {
		panic("cannot withdraw after final decision")
	}
	if p.Status == "reviewing" {
		count := 0
		for _, r := range p.Reviews[p.ReviewStart:] {
			if r.Round == p.Round {
				count++
			}
		}
		if count == 2 {
			panic("both reviews exist; finalize the rule first")
		}
	}
	p.Status = "withdrawn"
	record(p, actor, "withdrawn", "")
}

// Restart abandons all votes in the old round; it never carries selected approvals forward.
// No timeout is claimed. A chair can still obstruct assignment; the author can exit before both reviews.
func RestartReview(cur realm, id int, reason string) {
	p := proposal(id)
	actor := cur.Previous().Address()
	if actor != space(p.WorkspaceID).Chair {
		panic("only workspace chair may restart")
	}
	if p.Status != "reviewing" {
		panic("proposal is not in review")
	}
	count := 0
	for _, r := range p.Reviews[p.ReviewStart:] {
		if r.Round == p.Round {
			count++
		}
	}
	if count == 2 {
		panic("both reviews exist; finalize the rule first")
	}
	reason = text(reason, 500)
	if p.Round >= 100 {
		panic("round capacity reached")
	}
	record(p, actor, "round abandoned", reason)
	p.Round++
	p.ReviewStart = len(p.Reviews)
	p.Reviewers = nil
	p.Status = "submitted"
	p.Versions = append(p.Versions, Version{p.Round, p.Summary, "restarted", reason})
	record(p, actor, "round restarted", reason)
}
