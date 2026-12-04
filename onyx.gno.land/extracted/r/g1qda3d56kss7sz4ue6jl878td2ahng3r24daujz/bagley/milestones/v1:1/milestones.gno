// Contributor milestones with exact native funding and a fixed external receipt target.
package milestones

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/x/social/threads/v0"
	"strings"
	"time"
)

const Path = "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/milestones/v1"
const day int64 = 86400000

type project struct {
	RepositoryID string
	Repository   string
	Reviewer     address
}

type milestone struct {
	ID                int64
	Project           int64
	Issue             int64
	Title             string
	Deliverable       string
	Sponsor           address
	Contributor       address
	Amount            string
	AcceptBy          int64
	SubmitBy          int64
	ReviewBy          int64
	SettleBy          int64
	Digest            string
	Funded            bool
	Accepted          bool
	PR                int64
	Commit            string
	Evidence          string
	Revision          int64
	Review            string
	ReviewNote        string
	SponsorCancel     bool
	ContributorCancel bool
	Cancelled         bool
	Refunded          bool
	Receipt           int64
	ReceiptHeight     int64
}

var projects = make(map[int64]project)
var milestones = make(map[int64]*milestone)
var projectCount int64
var milestoneCount int64

func direct(cur realm) address {
	terms.Require(cur.IsCurrent() && cur.Previous().IsUserCall(), "direct account call required")
	return cur.Previous().Address()
}

func now() int64 { return time.Now().UnixMilli() }

func lookup(id int64) *milestone {
	m := milestones[id]
	terms.Require(m != nil, "milestone not found")
	return m
}

func number(text string, limit int) bool {
	if len(text) == 0 || len(text) > limit || text[0] == '0' {
		return false
	}
	for _, c := range text {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func repositoryName(value string) bool {
	parts := strings.Split(value, "/")
	if len(parts) != 2 || len(value) > 140 {
		return false
	}
	for _, part := range parts {
		if part == "" || part == "." || part == ".." {
			return false
		}
		for _, c := range part {
			if (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') && (c < '0' || c > '9') && c != '-' && c != '_' && c != '.' {
				return false
			}
		}
	}
	return true
}

func RegisterProject(cur realm, repositoryID, repository string) int64 {
	reviewer := direct(cur)
	terms.Require(number(repositoryID, 20) && repositoryName(repository), "invalid repository")
	projectCount++
	projects[projectCount] = project{RepositoryID: repositoryID, Repository: repository, Reviewer: reviewer}
	return projectCount
}

func Create(cur realm, projectID, issue int64, title, deliverable string, contributor address, amount, acceptBy, submitBy, reviewBy, settleBy int64) int64 {
	sponsor := direct(cur)
	p, ok := projects[projectID]
	terms.Require(ok && issue > 0, "choose an existing project and issue")
	terms.Require(terms.Address(string(contributor)) && contributor != sponsor && contributor != p.Reviewer, "contributor must be separate from sponsor and reviewer")
	terms.Require(len(strings.TrimSpace(title)) > 0 && len(title) <= 100 && len(strings.TrimSpace(deliverable)) > 0 && len(deliverable) <= 800, "invalid deliverable")
	terms.Require(amount > 0 && amount <= terms.MaxAmount, "invalid amount")
	terms.Require(acceptBy > now() && submitBy > acceptBy && reviewBy > submitBy && settleBy > reviewBy && settleBy <= now()+30*day, "deadlines must be ordered within 30 days")
	milestoneCount++
	m := &milestone{ID: milestoneCount, Project: projectID, Issue: issue, Title: title, Deliverable: deliverable, Sponsor: sponsor, Contributor: contributor, Amount: terms.Number(amount), AcceptBy: acceptBy, SubmitBy: submitBy, ReviewBy: reviewBy, SettleBy: settleBy}
	m.Digest = terms.Digest([]string{"bagley/milestone/v1", runtime.ChainID(), Path, terms.Number(m.ID), terms.Number(projectID), p.RepositoryID, p.Repository, string(p.Reviewer), terms.Number(issue), title, deliverable, string(sponsor), string(contributor), m.Amount, terms.Number(acceptBy), terms.Number(submitBy), terms.Number(reviewBy), terms.Number(settleBy)})
	milestones[m.ID] = m
	return m.ID
}

func active(m *milestone, digest string) {
	terms.Require(m.Digest == digest && m.Receipt == 0 && !m.Cancelled && !m.Refunded && now() < m.SettleBy, "milestone is closed or terms do not match")
}

func Fund(cur realm, id int64, digest string) {
	caller := direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(caller == m.Sponsor && !m.Funded && now() < m.AcceptBy, "funding is unavailable")
	coins := unsafe.OriginSend()
	terms.Require(len(coins) == 1 && coins[0].Denom == "ugnot" && terms.Number(coins[0].Amount) == m.Amount, "send the exact deposit")
	m.Funded = true
}

func Accept(cur realm, id int64, digest string) {
	caller := direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(caller == m.Contributor && m.Funded && !m.Accepted && now() < m.AcceptBy, "acceptance is unavailable")
	m.Accepted = true
}

func isCommit(value string) bool {
	if len(value) != 40 {
		return false
	}
	for _, c := range value {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func Submit(cur realm, id int64, digest string, pr int64, commit string) {
	caller := direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(caller == m.Contributor && m.Accepted && now() < m.SubmitBy && m.Review != "accepted", "submission is unavailable")
	terms.Require(pr > 0 && isCommit(commit), "supply a pull request and its exact commit")
	m.Revision++
	m.PR = pr
	m.Commit = commit
	m.Evidence = terms.Digest([]string{"bagley/evidence/v1", m.Digest, terms.Number(m.Revision), terms.Number(pr), commit})
	m.Review = "pending"
	m.ReviewNote = ""
}

func Review(cur realm, id int64, digest, evidence string, accept bool, note string) {
	caller := direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(caller == projects[m.Project].Reviewer && m.Review == "pending" && now() < m.ReviewBy && evidence == m.Evidence, "review is unavailable or evidence changed")
	terms.Require(len(note) <= 400 && (accept || len(strings.TrimSpace(note)) > 0), "provide a change request within 400 bytes")
	m.ReviewNote = note
	if accept {
		m.Review = "accepted"
	} else {
		m.Review = "changes"
	}
}

func Cancel(cur realm, id int64, digest string, consent bool) {
	caller := direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(caller == m.Sponsor || caller == m.Contributor, "only sponsor or contributor")
	if caller == m.Sponsor {
		m.SponsorCancel = consent
		if !m.Accepted && consent {
			m.Cancelled = true
		}
	} else {
		terms.Require(m.Accepted, "milestone has not been accepted")
		m.ContributorCancel = consent
	}
	if m.SponsorCancel && m.ContributorCancel {
		m.Cancelled = true
	}
}

func refundable(m *milestone) bool {
	return m.Funded && m.Receipt == 0 && !m.Refunded && (m.Cancelled || now() >= m.SettleBy ||
		(!m.Accepted && now() >= m.AcceptBy) || (m.PR == 0 && now() >= m.SubmitBy) ||
		(m.Review != "accepted" && now() >= m.ReviewBy))
}

func Refund(cur realm, id int64, digest string) {
	caller := direct(cur)
	m := lookup(id)
	terms.Require(caller == m.Sponsor && digest == m.Digest && refundable(m), "refund is unavailable")
	m.Refunded = true
	send(cur, m.Sponsor, m.Amount)
}

func send(cur realm, to address, amount string) {
	n := int64(0)
	for _, c := range amount {
		n = n*10 + int64(c-'0')
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: n}})
}

func discussion(id int64) string { return Path + "/" + terms.Number(id) }

func Settle(cur realm, id int64, digest, evidence string) {
	_ = direct(cur)
	m := lookup(id)
	active(m, digest)
	terms.Require(m.Funded && m.Accepted && m.Review == "accepted" && evidence == m.Evidence, "accepted evidence and funding required")
	m.ReceiptHeight = runtime.ChainHeight()
	send(cur, m.Contributor, m.Amount)
	body := "Bagley settled milestone " + terms.Number(id) + ". Evidence: https://github.com/" + projects[m.Project].Repository + "/pull/" + terms.Number(m.PR) + " at " + m.Commit
	m.Receipt = threads.Post(cross(cur), discussion(id), body)
	terms.Require(m.Receipt > 0, "external receipt missing")
	chain.Emit("MilestoneSettled", "id", terms.Number(id), "digest", m.Digest, "evidence", m.Evidence, "receipt", terms.Number(m.Receipt))
}

func encodeMilestone(m *milestone) string {
	q, n, b := terms.Quote, terms.Number, terms.Bool
	return "{" + strings.Join([]string{
		"\"ID\":" + n(m.ID), "\"Project\":" + n(m.Project), "\"Issue\":" + n(m.Issue),
		"\"Title\":" + q(m.Title), "\"Deliverable\":" + q(m.Deliverable), "\"Sponsor\":" + q(string(m.Sponsor)),
		"\"Contributor\":" + q(string(m.Contributor)), "\"Amount\":" + q(m.Amount),
		"\"AcceptBy\":" + n(m.AcceptBy), "\"SubmitBy\":" + n(m.SubmitBy), "\"ReviewBy\":" + n(m.ReviewBy),
		"\"SettleBy\":" + n(m.SettleBy), "\"Digest\":" + q(m.Digest), "\"Funded\":" + b(m.Funded),
		"\"Accepted\":" + b(m.Accepted), "\"PR\":" + n(m.PR), "\"Commit\":" + q(m.Commit),
		"\"Evidence\":" + q(m.Evidence), "\"Revision\":" + n(m.Revision), "\"Review\":" + q(m.Review),
		"\"ReviewNote\":" + q(m.ReviewNote), "\"SponsorCancel\":" + b(m.SponsorCancel),
		"\"ContributorCancel\":" + b(m.ContributorCancel), "\"Cancelled\":" + b(m.Cancelled),
		"\"Refunded\":" + b(m.Refunded), "\"Receipt\":" + n(m.Receipt), "\"ReceiptHeight\":" + n(m.ReceiptHeight),
	}, ",") + "}"
}

func encodeProject(p project) string {
	q := terms.Quote
	return "{\"RepositoryID\":" + q(p.RepositoryID) + ",\"Repository\":" + q(p.Repository) + ",\"Reviewer\":" + q(string(p.Reviewer)) + "}"
}

func GetJSON(id int64) string     { return encodeMilestone(lookup(id)) }
func ProjectJSON(id int64) string { return encodeProject(projects[id]) }
func Count() int64                { return milestoneCount }

func ListJSON(before int64) string {
	if before <= 0 || before > milestoneCount+1 {
		before = milestoneCount + 1
	}
	items := make([]string, 0, 20)
	for id := before - 1; id > 0 && len(items) < 20; id-- {
		items = append(items, encodeMilestone(milestones[id]))
	}
	return "[" + strings.Join(items, ",") + "]"
}

func ProjectsJSON() string {
	out := make([]string, 0, 20)
	for id := projectCount; id > 0 && id > projectCount-20; id-- {
		out = append(out, terms.Quote(terms.Number(id))+":"+encodeProject(projects[id]))
	}
	return "{" + strings.Join(out, ",") + "}"
}

func Balance(who address) int64    { return banker.NewReadonlyBanker().GetCoin(who, "ugnot") }
func DiscussionCount(id int64) int { return threads.Count(discussion(id)) }

func Render(path string) string {
	id, ok := parseID(path)
	if !ok {
		return "# Bagley · Contributor milestones\n\nFund a GitHub issue, approve the exact contribution, and settle payment with an external discussion receipt.\n\nMilestones: " + terms.Number(milestoneCount)
	}
	m := lookup(id)
	return "# Bagley milestone " + terms.Number(id) + "\n\n```json\n" + strings.ReplaceAll(encodeMilestone(m), "`", "\\u0060") + "\n```\n\n" + threads.RenderBlockFor(discussion(id))
}

func parseID(path string) (int64, bool) {
	if !number(path, 15) {
		return 0, false
	}
	n := int64(0)
	for _, c := range path {
		n = n*10 + int64(c-'0')
	}
	return n, milestones[n] != nil
}
