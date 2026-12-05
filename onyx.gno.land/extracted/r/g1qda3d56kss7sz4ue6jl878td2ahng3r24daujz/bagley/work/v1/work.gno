// Project funding, contributor selection and review with bounded, auditable escrow.
package work

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/workrules/v1"
	"gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/x/social/threads/v0"
	"strings"
	"time"
)

const Path = "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/work/v1"
const lifetimeLimit int64 = 1000000000000000

type project struct {
	ID                                      int64
	Owner                                   address
	RepositoryID, Repository, Title, Digest string
	Reviewers                               []address
	Quorum                                  int
	Arbiters                                []address
	ArbiterQuorum                           int
	SessionCap                              int64
	Tasks                                   []int64
}
type application struct {
	Who   address
	Pitch string
}
type backing struct {
	Who     address
	Amount  int64
	Claimed bool
}
type vote struct {
	Who    address
	Accept bool
	Note   string
}
type decision struct {
	Who         address
	BasisPoints int64
	Note        string
}
type task struct {
	ID, Project, Issue                                  int64
	Title, Deliverable, Digest                          string
	Target, Funded, WorkBy, ReviewBy, ResolveBy         int64
	Worker                                              address
	Applications                                        []application
	Backers                                             []backing
	Votes                                               []vote
	Decisions                                           []decision
	State                                               string
	PR, Revision                                        int64
	Commit, Evidence, Dispute, Resolution               string
	BasisPoints, Paid, Refunded, Receipt, ReceiptHeight int64
	OwnerCancel, WorkerCancel                           bool
	Rating                                              int64
	RatingNote                                          string
}
type profile struct {
	Name, Bio                                                        string
	Earned, Contributions, Funded, Refunds, RatingTotal, RatingCount int64
	Recent                                                           []int64
}

var projects = make(map[int64]*project)
var tasks = make(map[int64]*task)
var profiles = make(map[address]*profile)
var projectCount, taskCount, deposited, paid, refunded int64
var sessionSpend = make(map[string]int64)

func direct(cur realm, payment bool) address {
	terms.Require(cur.IsCurrent() && cur.Previous().IsUserCall(), "direct account call required")
	_, _, _, session := runtime.GetSessionInfo()
	terms.Require(payment || !session, "session keys cannot perform privileged actions")
	if !payment {
		terms.Require(len(unsafe.OriginSend()) == 0, "this action accepts no coins")
	}
	return cur.Previous().Address()
}
func now() int64 { return time.Now().UnixMilli() }
func person(who address) *profile {
	if profiles[who] == nil {
		profiles[who] = &profile{}
	}
	return profiles[who]
}
func touch(who address, id int64) {
	p := person(who)
	out := []int64{id}
	for _, old := range p.Recent {
		if old != id && len(out) < 20 {
			out = append(out, old)
		}
	}
	p.Recent = out
}
func projectAt(id int64) *project {
	p := projects[id]
	terms.Require(p != nil, "project not found")
	return p
}
func taskAt(id int64) *task       { t := tasks[id]; terms.Require(t != nil, "milestone not found"); return t }
func text(s string, max int) bool { return len(strings.TrimSpace(s)) > 0 && len(s) <= max }
func repo(s string) bool          { return workrules.Repository(s) }
func digits(s string, max int) bool {
	if len(s) == 0 || len(s) > max || s[0] == '0' {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}
func contains(list []address, who address) bool {
	for _, a := range list {
		if a == who {
			return true
		}
	}
	return false
}
func reviewerList(list []address) string {
	out := []string{}
	for _, a := range list {
		out = append(out, string(a))
	}
	return strings.Join(out, ",")
}
func commit(s string) bool { return workrules.Commit(s) }
func SetProfile(cur realm, name, bio string) {
	who := direct(cur, false)
	terms.Require(text(name, 60) && len(bio) <= 300, "use a name within 60 bytes and bio within 300 bytes")
	p := person(who)
	p.Name = name
	p.Bio = bio
}
func CreateProject(cur realm, repositoryID, repository, title, reviewers string, quorum int, arbiters string, arbiterQuorum int, sessionCap int64) int64 {
	owner := direct(cur, false)
	terms.Require(digits(repositoryID, 20) && repo(repository) && text(title, 100), "invalid project metadata")
	judges := []address{}
	for _, raw := range strings.Split(arbiters, ",") {
		a := address(strings.TrimSpace(raw))
		terms.Require(terms.Address(string(a)) && a != owner && !contains(judges, a), "name distinct, separate arbiters")
		judges = append(judges, a)
	}
	terms.Require(len(judges) > 0 && len(judges) <= 5 && arbiterQuorum > 0 && arbiterQuorum <= len(judges) && sessionCap >= 0 && sessionCap <= terms.MaxAmount, "invalid arbitration quorum or session cap")
	list := []address{}
	for _, raw := range strings.Split(reviewers, ",") {
		a := address(strings.TrimSpace(raw))
		terms.Require(terms.Address(string(a)) && !contains(judges, a) && !contains(list, a), "invalid or repeated reviewer")
		list = append(list, a)
	}
	terms.Require(len(list) > 0 && len(list) <= 5 && quorum > 0 && quorum <= len(list), "choose one to five reviewers and a valid quorum")
	projectCount++
	p := &project{ID: projectCount, Owner: owner, RepositoryID: repositoryID, Repository: repository, Title: title, Reviewers: list, Quorum: quorum, Arbiters: judges, ArbiterQuorum: arbiterQuorum, SessionCap: sessionCap}
	p.Digest = terms.Digest([]string{"bagley/work/project/v1", runtime.ChainID(), Path, terms.Number(p.ID), string(owner), repositoryID, repository, title, reviewerList(list), terms.Number(int64(quorum)), reviewerList(judges), terms.Number(int64(arbiterQuorum)), terms.Number(sessionCap)})
	projects[p.ID] = p
	return p.ID
}
func CreateMilestone(cur realm, projectID, issue int64, title, deliverable string, target, workBy, reviewBy, resolveBy int64) int64 {
	who := direct(cur, false)
	p := projectAt(projectID)
	terms.Require(who == p.Owner && len(p.Tasks) < 20, "only owner; maximum 20 milestones per project")
	terms.Require(issue > 0 && issue <= 9999999999 && text(title, 100) && text(deliverable, 800), "invalid issue or deliverable")
	terms.Require(target > 0 && target <= terms.MaxAmount, "invalid target")
	terms.Require(workBy > now() && reviewBy > workBy && resolveBy > reviewBy && resolveBy <= now()+90*86400000, "deadlines must increase within 90 days")
	taskCount++
	t := &task{ID: taskCount, Project: projectID, Issue: issue, Title: title, Deliverable: deliverable, Target: target, WorkBy: workBy, ReviewBy: reviewBy, ResolveBy: resolveBy, State: "open"}
	t.Digest = terms.Digest([]string{"bagley/work/terms/v1", runtime.ChainID(), Path, terms.Number(t.ID), p.Digest, terms.Number(issue), title, deliverable, terms.Number(target), terms.Number(workBy), terms.Number(reviewBy), terms.Number(resolveBy)})
	tasks[t.ID] = t
	p.Tasks = append(p.Tasks, t.ID)
	touch(who, t.ID)
	return t.ID
}
func matching(id int64, digest string) *task {
	t := taskAt(id)
	terms.Require(t.Digest == digest, "terms changed")
	return t
}
func Fund(cur realm, id int64, digest string, amount int64) {
	who := direct(cur, true)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(!contains(p.Arbiters, who), "an arbiter cannot fund the work they judge")
	terms.Require(t.State == "open" && now() < t.WorkBy && amount > 0 && amount <= t.Target-t.Funded, "funding is closed or exceeds target")
	terms.Require(deposited <= lifetimeLimit-amount, "lifetime funding limit reached")
	key, expiry, _, session := runtime.GetSessionInfo()
	if session {
		tag := terms.Number(p.ID) + "/" + string(key) + "/" + terms.Number(expiry)
		terms.Require(p.SessionCap > 0 && amount <= p.SessionCap-sessionSpend[tag], "delegated funding cap exceeded")
		sessionSpend[tag] += amount
	}
	coins := unsafe.OriginSend()
	terms.Require(len(coins) == 1 && coins[0].Denom == "ugnot" && coins[0].Amount == amount, "send the exact ugnot contribution")
	index := -1
	for i, b := range t.Backers {
		if b.Who == who {
			index = i
		}
	}
	terms.Require(index >= 0 || len(t.Backers) < 16, "maximum 16 backers")
	if index >= 0 {
		t.Backers[index].Amount += amount
	} else {
		t.Backers = append(t.Backers, backing{Who: who, Amount: amount})
	}
	t.Funded += amount
	deposited += amount
	person(who).Funded += amount
	touch(who, id)
}
func Apply(cur realm, id int64, digest, pitch string) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(t.State == "open" && now() < t.WorkBy && who != p.Owner && !contains(p.Arbiters, who) && !contains(p.Reviewers, who), "applications are closed or role conflicts")
	terms.Require(text(pitch, 400), "describe your approach within 400 bytes")
	for _, b := range t.Backers {
		terms.Require(b.Who != who, "a backer cannot be the paid contributor")
	}
	for i, a := range t.Applications {
		if a.Who == who {
			t.Applications[i].Pitch = pitch
			touch(who, id)
			return
		}
	}
	terms.Require(len(t.Applications) < 16, "maximum 16 applications")
	t.Applications = append(t.Applications, application{Who: who, Pitch: pitch})
	touch(who, id)
}
func Assign(cur realm, id int64, digest string, worker address) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(who == p.Owner && t.State == "open" && t.Funded == t.Target && now() < t.WorkBy, "assignment requires owner, full funding and an open milestone")
	found := false
	for _, a := range t.Applications {
		if a.Who == worker {
			found = true
		}
	}
	for _, b := range t.Backers {
		terms.Require(b.Who != worker, "a backer cannot be the paid contributor")
	}
	terms.Require(found, "select a signed applicant")
	t.Worker = worker
	t.State = "assigned"
	touch(worker, id)
}
func Submit(cur realm, id int64, digest string, pr int64, head string) {
	who := direct(cur, false)
	t := matching(id, digest)
	terms.Require(who == t.Worker && (t.State == "assigned" || t.State == "changes" || t.State == "submitted") && now() < t.WorkBy, "submission is unavailable")
	terms.Require(pr > 0 && pr <= 9999999999 && commit(head), "invalid pull request or commit")
	t.PR = pr
	t.Commit = head
	t.Revision++
	t.Votes = []vote{}
	t.State = "submitted"
	t.Evidence = terms.Digest([]string{"bagley/work/evidence/v1", t.Digest, terms.Number(t.Revision), terms.Number(pr), head})
	touch(who, id)
}
func Review(cur realm, id int64, digest, evidence string, accept bool, note string) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(contains(p.Reviewers, who) && t.State == "submitted" && now() < t.ReviewBy && evidence == t.Evidence, "review unavailable or revision changed")
	terms.Require(len(note) <= 400 && (accept || text(note, 400)), "provide a reason for changes within 400 bytes")
	for _, v := range t.Votes {
		terms.Require(v.Who != who, "already reviewed this revision")
	}
	t.Votes = append(t.Votes, vote{Who: who, Accept: accept, Note: note})
	touch(who, id)
	if !accept {
		t.State = "changes"
		return
	}
	if len(t.Votes) >= p.Quorum {
		t.State = "approved"
		t.BasisPoints = 10000
	}
}
func Dispute(cur realm, id int64, digest, reason string) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require((who == p.Owner || who == t.Worker) && t.PR > 0 && (t.State == "submitted" || t.State == "changes" || t.State == "approved") && now() < t.ResolveBy, "dispute unavailable")
	terms.Require(text(reason, 600), "explain the dispute within 600 bytes")
	t.Dispute = reason
	t.State = "disputed"
	for _, a := range p.Arbiters {
		touch(a, id)
	}
}
func Resolve(cur realm, id int64, digest string, basisPoints int64, reason string) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(contains(p.Arbiters, who) && t.State == "disputed" && now() < t.ResolveBy, "only a named arbiter before the deadline")
	terms.Require(basisPoints >= 0 && basisPoints <= 10000 && text(reason, 600), "invalid split or resolution")
	for _, d := range t.Decisions {
		terms.Require(d.Who != who, "arbitration vote already recorded")
	}
	t.Decisions = append(t.Decisions, decision{Who: who, BasisPoints: basisPoints, Note: reason})
	count := 0
	for _, d := range t.Decisions {
		if d.BasisPoints == basisPoints {
			count++
		}
	}
	if count >= p.ArbiterQuorum {
		t.BasisPoints = basisPoints
		t.Resolution = reason
		t.State = "resolved"
	}
}
func Rate(cur realm, id int64, digest string, rating int64, note string) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(who == p.Owner && t.State == "settled" && t.Paid > 0 && t.Rating == 0, "only owner may rate paid work once")
	terms.Require(rating >= 1 && rating <= 5 && len(note) <= 400, "choose one to five stars and a short note")
	t.Rating = rating
	t.RatingNote = note
	s := person(t.Worker)
	s.RatingCount++
	s.RatingTotal += rating
}
func send(cur realm, to address, amount int64) {
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
	}
}
func Settle(cur realm, id int64, digest, evidence string) {
	_ = direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require((t.State == "approved" || t.State == "resolved") && evidence == t.Evidence && now() < t.ResolveBy, "settlement unavailable or revision changed")
	total := int64(0)
	for _, b := range t.Backers {
		total += workrules.Share(b.Amount, t.BasisPoints)
	}
	t.State = "settled"
	t.Paid = total
	t.ReceiptHeight = runtime.ChainHeight()
	send(cur, t.Worker, total)
	body := "Bagley work " + terms.Number(id) + ". Commit: https://github.com/" + p.Repository + "/commit/" + t.Commit + ". Payout: " + terms.Number(total) + "ugnot. Outcome: " + terms.Number(t.BasisPoints) + "bps."
	t.Receipt = threads.Post(cross(cur), Path+"/"+terms.Number(id), body)
	terms.Require(t.Receipt > 0, "external receipt missing")
	paid += total
	s := person(t.Worker)
	s.Earned += total
	if total > 0 {
		s.Contributions++
	}
	touch(t.Worker, id)
	chain.Emit("WorkSettled", "id", terms.Number(id), "digest", t.Digest, "evidence", t.Evidence, "receipt", terms.Number(t.Receipt), "paid", terms.Number(total), "bps", terms.Number(t.BasisPoints))
}
func Cancel(cur realm, id int64, digest string, consent bool) {
	who := direct(cur, false)
	t := matching(id, digest)
	p := projectAt(t.Project)
	terms.Require(t.State != "settled" && t.State != "cancelled" && (who == p.Owner || who == t.Worker), "cancellation unavailable")
	if who == p.Owner {
		t.OwnerCancel = consent
	} else {
		t.WorkerCancel = consent
	}
	if (t.Worker == address("") && t.OwnerCancel) || (t.OwnerCancel && t.WorkerCancel) {
		t.State = "cancelled"
	}
}
func Expire(cur realm, id int64, digest string) {
	_ = direct(cur, false)
	t := matching(id, digest)
	terms.Require(t.State != "settled" && t.State != "cancelled", "milestone already closed")
	terms.Require(now() >= t.ResolveBy || ((t.State == "open" || t.State == "assigned") && now() >= t.WorkBy) || ((t.State == "submitted" || t.State == "changes") && now() >= t.ReviewBy), "deadline has not elapsed")
	t.State = "cancelled"
}
func Refund(cur realm, id int64, digest string) {
	who := direct(cur, false)
	t := matching(id, digest)
	terms.Require(t.State == "cancelled" || (t.State == "settled" && t.BasisPoints < 10000), "refund unavailable")
	for i, b := range t.Backers {
		if b.Who == who {
			terms.Require(!b.Claimed, "refund already claimed")
			amount := b.Amount
			if t.State == "settled" {
				amount -= workrules.Share(b.Amount, t.BasisPoints)
			}
			terms.Require(amount > 0, "no refundable balance")
			t.Backers[i].Claimed = true
			t.Refunded += amount
			refunded += amount
			person(who).Refunds += amount
			send(cur, who, amount)
			return
		}
	}
	panic("no contribution from this account")
}
func nums(list []int64) string {
	out := []string{}
	for _, n := range list {
		out = append(out, terms.Number(n))
	}
	return "[" + strings.Join(out, ",") + "]"
}
func pair(key, value string) string          { return terms.Quote(key) + ":" + value }
func quoted(key, value string) string        { return pair(key, terms.Quote(value)) }
func integer(key string, value int64) string { return pair(key, terms.Number(value)) }
func amount(key string, value int64) string  { return quoted(key, terms.Number(value)) }
func encodeProject(p *project) string {
	judges := []string{}
	for _, a := range p.Arbiters {
		judges = append(judges, terms.Quote(string(a)))
	}
	reviewers := []string{}
	for _, a := range p.Reviewers {
		reviewers = append(reviewers, terms.Quote(string(a)))
	}
	return "{" + strings.Join([]string{integer("ID", p.ID), quoted("Owner", string(p.Owner)), quoted("RepositoryID", p.RepositoryID), quoted("Repository", p.Repository), quoted("Title", p.Title), quoted("Digest", p.Digest), pair("Reviewers", "["+strings.Join(reviewers, ",")+"]"), integer("Quorum", int64(p.Quorum)), pair("Arbiters", "["+strings.Join(judges, ",")+"]"), integer("ArbiterQuorum", int64(p.ArbiterQuorum)), amount("SessionCap", p.SessionCap), pair("Tasks", nums(p.Tasks))}, ",") + "}"
}
func encodeTask(t *task) string {
	apps, backers, votes := []string{}, []string{}, []string{}
	decisions := []string{}
	for _, d := range t.Decisions {
		decisions = append(decisions, "{"+quoted("Who", string(d.Who))+","+integer("BasisPoints", d.BasisPoints)+","+quoted("Note", d.Note)+"}")
	}
	for _, a := range t.Applications {
		apps = append(apps, "{"+quoted("Who", string(a.Who))+","+quoted("Pitch", a.Pitch)+"}")
	}
	for _, b := range t.Backers {
		backers = append(backers, "{"+quoted("Who", string(b.Who))+","+amount("Amount", b.Amount)+","+pair("Claimed", terms.Bool(b.Claimed))+"}")
	}
	for _, v := range t.Votes {
		votes = append(votes, "{"+quoted("Who", string(v.Who))+","+pair("Accept", terms.Bool(v.Accept))+","+quoted("Note", v.Note)+"}")
	}
	return "{" + strings.Join([]string{integer("ID", t.ID), integer("Project", t.Project), integer("Issue", t.Issue), quoted("Title", t.Title), quoted("Deliverable", t.Deliverable), quoted("Digest", t.Digest), amount("Target", t.Target), amount("Funded", t.Funded), integer("WorkBy", t.WorkBy), integer("ReviewBy", t.ReviewBy), integer("ResolveBy", t.ResolveBy), quoted("Worker", string(t.Worker)), pair("Applications", "["+strings.Join(apps, ",")+"]"), pair("Backers", "["+strings.Join(backers, ",")+"]"), pair("Votes", "["+strings.Join(votes, ",")+"]"), pair("Decisions", "["+strings.Join(decisions, ",")+"]"), integer("Rating", t.Rating), quoted("RatingNote", t.RatingNote), quoted("State", t.State), integer("PR", t.PR), integer("Revision", t.Revision), quoted("Commit", t.Commit), quoted("Evidence", t.Evidence), quoted("Dispute", t.Dispute), quoted("Resolution", t.Resolution), integer("BasisPoints", t.BasisPoints), amount("Paid", t.Paid), amount("Refunded", t.Refunded), integer("Receipt", t.Receipt), integer("ReceiptHeight", t.ReceiptHeight), pair("OwnerCancel", terms.Bool(t.OwnerCancel)), pair("WorkerCancel", terms.Bool(t.WorkerCancel))}, ",") + "}"
}
func ProjectJSON(id int64) string { return encodeProject(projectAt(id)) }
func GetJSON(id int64) string     { return encodeTask(taskAt(id)) }
func ProjectsJSON(before int64) string {
	if before <= 0 || before > projectCount+1 {
		before = projectCount + 1
	}
	out := []string{}
	for i := before - 1; i > 0 && len(out) < 20; i-- {
		out = append(out, encodeProject(projects[i]))
	}
	return "[" + strings.Join(out, ",") + "]"
}
func ListJSON(before int64) string {
	if before <= 0 || before > taskCount+1 {
		before = taskCount + 1
	}
	out := []string{}
	for i := before - 1; i > 0 && len(out) < 20; i-- {
		out = append(out, encodeTask(tasks[i]))
	}
	return "[" + strings.Join(out, ",") + "]"
}
func ProjectTasksJSON(id int64) string {
	p := projectAt(id)
	out := []string{}
	for _, i := range p.Tasks {
		out = append(out, encodeTask(tasks[i]))
	}
	return "[" + strings.Join(out, ",") + "]"
}
func ProfileJSON(who address) string {
	p := profiles[who]
	if p == nil {
		p = &profile{}
	}
	return "{" + strings.Join([]string{quoted("Address", string(who)), quoted("Name", p.Name), quoted("Bio", p.Bio), amount("Earned", p.Earned), integer("Contributions", p.Contributions), amount("Funded", p.Funded), amount("Refunds", p.Refunds), integer("RatingTotal", p.RatingTotal), integer("RatingCount", p.RatingCount), pair("Recent", nums(p.Recent))}, ",") + "}"
}
func Count() int64              { return taskCount }
func Clock() int64              { return now() }
func ProjectCount() int64       { return projectCount }
func Balance(who address) int64 { return banker.NewReadonlyBanker().GetCoin(who, "ugnot") }
func AccountingJSON() string {
	return "{" + amount("Deposited", deposited) + "," + amount("Paid", paid) + "," + amount("Refunded", refunded) + "," + amount("Liability", deposited-paid-refunded) + "}"
}
func Render(path string) string {
	if path == "" {
		return "# Bagley · Contribution workspace\n\nProject milestones, shared funding, signed applications, exact-commit review and independent settlement receipts.\n\n```json\n" + AccountingJSON() + "\n```\n\n[Open workspace](https://bagley-ebon.vercel.app/#/work)\n"
	}
	if digits(path, 15) {
		id := int64(0)
		for _, c := range path {
			id = id*10 + int64(c-'0')
		}
		return "# Bagley contribution\n\n```json\n" + strings.ReplaceAll(GetJSON(id), "`", "\\u0060") + "\n```\n\n" + threads.RenderBlockFor(Path+"/"+path)
	}
	return "# Not found"
}
