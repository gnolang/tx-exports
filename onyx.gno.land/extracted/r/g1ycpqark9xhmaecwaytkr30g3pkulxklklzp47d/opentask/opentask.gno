// Package opentask is the verification layer of OpenTask: projects publish
// contribution opportunities, contributors submit evidence of their work, and
// project admins verify it. Every approval becomes a verified contribution
// record, and a contributor's reputation is derived only from those records.
//
// Evidence files stay off-chain; the realm stores references to them, the
// verification decisions and who made them. Profiles are pseudonymous: a
// handle, a headline and self-declared skills, never personal data.
//
// Opportunity lifecycle:
//
//	open -> assigned (claim, or apply + admin assigns) -> submitted
//	submitted -> approved (verified record created)
//	submitted -> revision (contributor resubmits)
//	submitted -> open (rejected: task reopens, counts against the contributor)
package opentask

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

type Status string

const (
	Open      Status = "open"
	Assigned  Status = "assigned"
	Submitted Status = "submitted"
	Revision  Status = "revision"
	Approved  Status = "approved"
)

// Categories accepted by the realm. The website shows the MVP subset
// (development, design, writing); the rest are accepted so they can be
// introduced later without redeploying the realm.
var categories = []string{"development", "design", "writing", "research", "marketing", "community"}

// Evidence kinds a submission link can have.
var evidenceKinds = []string{"pr", "repo", "design", "doc", "report", "other"}

const (
	MaxActiveTasks = 3 // unfinished tasks one contributor can hold
	MaxEvidence    = 5
	MaxAdmins      = 10
)

type Project struct {
	ID          int
	Name        string
	Description string
	LogoURL     string
	Links       []string
	Owner       address
	Admins      []address // includes the owner
	CreatedAt   int64
}

type Application struct {
	Applicant address
	Note      string
	CreatedAt int64
	Status    string // pending | assigned | declined
}

type Evidence struct {
	Kind string
	URL  string
}

type Submission struct {
	Contributor address
	Evidence    []Evidence
	Note        string
	CreatedAt   int64
	Decision    string // "" (pending) | approve | revise | reject
	Reviewer    address
	Feedback    string
	ReviewedAt  int64
}

type Task struct {
	ID           int
	ProjectID    int
	Title        string
	Description  string
	Category     string
	Skills       []string
	Requirements string // requirements and acceptance criteria
	Instructions string // how to submit
	Reward       string
	Deadline     int64  // unix seconds, 0 = none
	Mode         string // claim | apply
	Status       Status
	Contributor  address
	Applications []*Application
	Submissions  []*Submission
	Contribution int // verified record ID once approved, else -1
	CreatedAt    int64
	AssignedAt   int64
}

// Contribution is a verified record: the thing a contributor's reputation
// is made of. It is created only by an admin approving a submission.
type Contribution struct {
	ID          int
	TaskID      int
	ProjectID   int
	Contributor address
	Title       string
	Category    string
	Skills      []string
	Evidence    []Evidence
	ApprovedBy  address
	Feedback    string
	CreatedAt   int64
}

type Count struct {
	Name  string
	Count int
}

// Profile holds what a contributor says about themselves (handle, headline,
// skills, interests) next to what verified work shows (everything else).
type Profile struct {
	Address   address
	Handle    string
	Headline  string
	Skills    []string // self-declared
	Interests []string // self-declared
	JoinedAt  int64

	Contributions  []int   // verified record IDs, oldest first
	Projects       []int   // projects with at least one verified contribution
	ProvenSkills   []Count // from verified records
	Categories     []Count // from verified records
	Submissions    int
	Revisions      int
	Rejections     int
	ActiveTasks    int
	ApplicationsIn int // applications made
}

var (
	projects      []*Project
	tasks         []*Task
	contributions []*Contribution
	profiles      = avl.NewTree() // address -> *Profile
)

func now() int64 { return time.Now().Unix() }

func itoa(i int) string { return strconv.Itoa(i) }

/* ---------------- lookups ---------------- */

func getProject(id int) *Project {
	if id < 0 || id >= len(projects) {
		panic("project not found")
	}
	return projects[id]
}

func getTask(id int) *Task {
	if id < 0 || id >= len(tasks) {
		panic("opportunity not found")
	}
	return tasks[id]
}

func getProfile(addr address) (*Profile, bool) {
	v := profiles.Get(addr.String())
	if v == nil {
		return nil, false
	}
	return v.(*Profile), true
}

func mustProfile(addr address) *Profile {
	if p, ok := getProfile(addr); ok {
		return p
	}
	p := &Profile{Address: addr, JoinedAt: now()}
	profiles.Set(addr.String(), p)
	return p
}

func (p *Project) IsAdmin(a address) bool {
	for _, x := range p.Admins {
		if x == a {
			return true
		}
	}
	return false
}

func mustAdmin(p *Project, a address) {
	if !p.IsAdmin(a) {
		panic("only a project admin can do that")
	}
}

func (t *Task) Overdue() bool {
	return t.Deadline > 0 && now() > t.Deadline &&
		(t.Status == Open || t.Status == Assigned || t.Status == Revision)
}

func (t *Task) lastSubmission() *Submission {
	if len(t.Submissions) == 0 {
		return nil
	}
	return t.Submissions[len(t.Submissions)-1]
}

/* ---------------- profiles ---------------- */

// SetProfile sets the caller's public handle, headline and self-declared
// skills and interests (comma-separated). Keep it pseudonymous: everything
// here is public and permanent.
func SetProfile(cur realm, handle, headline, skills, interests string) {
	handle = strings.TrimSpace(handle)
	if handle == "" || len(handle) > 32 {
		panic("handle must be 1-32 characters")
	}
	if len(headline) > 120 {
		panic("headline must be at most 120 characters")
	}
	pr := mustProfile(cur.Previous().Address())
	pr.Handle = handle
	pr.Headline = strings.TrimSpace(headline)
	pr.Skills = splitList(skills, 12)
	pr.Interests = splitList(interests, 12)
	chain.Emit("ProfileUpdated", "address", pr.Address.String())
}

/* ---------------- projects ---------------- */

// CreateProject registers a project. The caller becomes its owner and first
// admin. links is comma-separated.
func CreateProject(cur realm, name, description, logoURL, links string) int {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 60 {
		panic("name must be 1-60 characters")
	}
	owner := cur.Previous().Address()
	p := &Project{
		ID: len(projects), Name: name, Description: description, LogoURL: strings.TrimSpace(logoURL),
		Links: splitURLs(links), Owner: owner, Admins: []address{owner}, CreatedAt: now(),
	}
	projects = append(projects, p)
	chain.Emit("ProjectCreated", "id", itoa(p.ID), "owner", owner.String())
	return p.ID
}

// UpdateProject changes a project's description, logo and links.
func UpdateProject(cur realm, projectID int, description, logoURL, links string) {
	p := getProject(projectID)
	mustAdmin(p, cur.Previous().Address())
	p.Description = description
	p.LogoURL = strings.TrimSpace(logoURL)
	p.Links = splitURLs(links)
	chain.Emit("ProjectUpdated", "id", itoa(p.ID))
}

// AddAdmin lets the owner give another address admin rights.
func AddAdmin(cur realm, projectID int, admin address) {
	p := getProject(projectID)
	if p.Owner != cur.Previous().Address() {
		panic("only the project owner can manage admins")
	}
	if !admin.IsValid() {
		panic("invalid address")
	}
	if p.IsAdmin(admin) {
		panic("already an admin")
	}
	if len(p.Admins) >= MaxAdmins {
		panic("too many admins")
	}
	p.Admins = append(p.Admins, admin)
	chain.Emit("AdminAdded", "project", itoa(p.ID), "admin", admin.String())
}

// RemoveAdmin lets the owner remove an admin. The owner always stays.
func RemoveAdmin(cur realm, projectID int, admin address) {
	p := getProject(projectID)
	if p.Owner != cur.Previous().Address() {
		panic("only the project owner can manage admins")
	}
	if admin == p.Owner {
		panic("the owner cannot be removed")
	}
	for i, a := range p.Admins {
		if a == admin {
			p.Admins = append(p.Admins[:i], p.Admins[i+1:]...)
			chain.Emit("AdminRemoved", "project", itoa(p.ID), "admin", admin.String())
			return
		}
	}
	panic("not an admin")
}

/* ---------------- opportunities ---------------- */

// PublishTask adds a contribution opportunity. skills is comma-separated,
// deadline is unix seconds (0 = none), mode is "claim" (first come) or
// "apply" (admins choose from applicants).
func PublishTask(cur realm, projectID int, title, description, category, skills, requirements, instructions, reward string, deadline int64, mode string) int {
	p := getProject(projectID)
	mustAdmin(p, cur.Previous().Address())
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 characters")
	}
	if !contains(categories, category) {
		panic("unknown category")
	}
	if mode == "" {
		mode = "claim"
	}
	if mode != "claim" && mode != "apply" {
		panic("mode must be claim or apply")
	}
	if deadline != 0 && deadline <= now() {
		panic("deadline must be in the future")
	}
	t := &Task{
		ID: len(tasks), ProjectID: projectID, Title: title, Description: description, Category: category,
		Skills: splitList(skills, 10), Requirements: requirements, Instructions: instructions, Reward: reward,
		Deadline: deadline, Mode: mode, Status: Open, Contribution: -1, CreatedAt: now(),
	}
	tasks = append(tasks, t)
	chain.Emit("TaskPublished", "id", itoa(t.ID), "project", itoa(projectID), "category", category)
	return t.ID
}

func mustBeEligible(t *Task, who address) *Profile {
	if t.Status != Open {
		panic("opportunity is not open")
	}
	if getProject(t.ProjectID).IsAdmin(who) {
		panic("project admins cannot take their own project's opportunities")
	}
	if t.Deadline > 0 && now() > t.Deadline {
		panic("deadline has passed")
	}
	pr := mustProfile(who)
	if pr.ActiveTasks >= MaxActiveTasks {
		panic("too many active tasks: finish or release one first")
	}
	return pr
}

func assign(t *Task, who address, pr *Profile) {
	pr.ActiveTasks++
	t.Status = Assigned
	t.Contributor = who
	t.AssignedAt = now()
	chain.Emit("TaskAssigned", "id", itoa(t.ID), "contributor", who.String())
}

// ClaimTask takes a claim-mode opportunity.
func ClaimTask(cur realm, taskID int) {
	t := getTask(taskID)
	if t.Mode != "claim" {
		panic("this opportunity takes applications")
	}
	who := cur.Previous().Address()
	assign(t, who, mustBeEligible(t, who))
}

// Apply asks to be assigned an apply-mode opportunity.
func Apply(cur realm, taskID int, note string) {
	t := getTask(taskID)
	if t.Mode != "apply" {
		panic("this opportunity is first come, first served: claim it")
	}
	who := cur.Previous().Address()
	if t.Status != Open {
		panic("opportunity is not open")
	}
	if getProject(t.ProjectID).IsAdmin(who) {
		panic("project admins cannot take their own project's opportunities")
	}
	for _, a := range t.Applications {
		if a.Applicant == who && a.Status == "pending" {
			panic("you already applied")
		}
	}
	if len(note) > 500 {
		panic("note must be at most 500 characters")
	}
	t.Applications = append(t.Applications, &Application{Applicant: who, Note: strings.TrimSpace(note), CreatedAt: now(), Status: "pending"})
	mustProfile(who).ApplicationsIn++
	chain.Emit("Applied", "id", itoa(t.ID), "applicant", who.String())
}

// AssignTask lets an admin pick a pending applicant. Other applicants are
// declined.
func AssignTask(cur realm, taskID int, applicant address) {
	t := getTask(taskID)
	mustAdmin(getProject(t.ProjectID), cur.Previous().Address())
	var picked *Application
	for _, a := range t.Applications {
		if a.Applicant == applicant && a.Status == "pending" {
			picked = a
		}
	}
	if picked == nil {
		panic("no pending application from that address")
	}
	pr := mustBeEligible(t, applicant)
	for _, a := range t.Applications {
		if a.Status == "pending" {
			a.Status = "declined"
		}
	}
	picked.Status = "assigned"
	assign(t, applicant, pr)
}

// ReleaseTask gives an assigned opportunity back to the board. The
// contributor or an admin (to free a stalled task) can call it.
func ReleaseTask(cur realm, taskID int) {
	t := getTask(taskID)
	who := cur.Previous().Address()
	if t.Status != Assigned && t.Status != Revision {
		panic("opportunity is not assigned")
	}
	if who != t.Contributor && !getProject(t.ProjectID).IsAdmin(who) {
		panic("only the contributor or a project admin can release it")
	}
	reopen(t)
	chain.Emit("TaskReleased", "id", itoa(t.ID))
}

func reopen(t *Task) {
	mustProfile(t.Contributor).ActiveTasks--
	t.Status = Open
	t.Contributor = ""
	t.AssignedAt = 0
}

// SubmitWork attaches evidence to an assigned opportunity. evidence is one
// link per line, each "kind|url" (kinds: pr, repo, design, doc, report,
// other); a bare URL counts as "other".
func SubmitWork(cur realm, taskID int, evidence, note string) {
	t := getTask(taskID)
	who := cur.Previous().Address()
	if t.Contributor != who {
		panic("only the assigned contributor can submit")
	}
	if t.Status != Assigned && t.Status != Revision {
		panic("opportunity is not awaiting a submission")
	}
	ev := parseEvidence(evidence)
	if len(note) > 1000 {
		panic("note must be at most 1000 characters")
	}
	t.Submissions = append(t.Submissions, &Submission{Contributor: who, Evidence: ev, Note: strings.TrimSpace(note), CreatedAt: now()})
	t.Status = Submitted
	mustProfile(who).Submissions++
	chain.Emit("WorkSubmitted", "id", itoa(t.ID), "contributor", who.String())
}

// Review records an admin's decision on the latest submission: "approve"
// creates a verified contribution record, "revise" asks for changes, and
// "reject" reopens the opportunity. Contributors can never verify their own
// work, even if they are later made admin.
func Review(cur realm, taskID int, decision, feedback string) {
	t := getTask(taskID)
	who := cur.Previous().Address()
	mustAdmin(getProject(t.ProjectID), who)
	if who == t.Contributor {
		panic("you cannot verify your own work")
	}
	if t.Status != Submitted {
		panic("nothing to review")
	}
	if (decision == "revise" || decision == "reject") && strings.TrimSpace(feedback) == "" {
		panic("feedback is required when asking for changes or rejecting")
	}
	if len(feedback) > 1000 {
		panic("feedback must be at most 1000 characters")
	}
	s := t.lastSubmission()
	s.Reviewer = who
	s.Feedback = strings.TrimSpace(feedback)
	s.ReviewedAt = now()
	pr := mustProfile(t.Contributor)

	switch decision {
	case "approve":
		s.Decision = "approve"
		c := &Contribution{
			ID: len(contributions), TaskID: t.ID, ProjectID: t.ProjectID, Contributor: t.Contributor,
			Title: t.Title, Category: t.Category, Skills: t.Skills, Evidence: s.Evidence,
			ApprovedBy: who, Feedback: s.Feedback, CreatedAt: now(),
		}
		contributions = append(contributions, c)
		t.Status = Approved
		t.Contribution = c.ID
		pr.ActiveTasks--
		pr.Contributions = append(pr.Contributions, c.ID)
		if !containsInt(pr.Projects, t.ProjectID) {
			pr.Projects = append(pr.Projects, t.ProjectID)
		}
		pr.Categories = bump(pr.Categories, t.Category)
		for _, sk := range t.Skills {
			pr.ProvenSkills = bump(pr.ProvenSkills, sk)
		}
		chain.Emit("ContributionVerified", "id", itoa(c.ID), "task", itoa(t.ID), "contributor", c.Contributor.String(), "approver", who.String())
	case "revise":
		s.Decision = "revise"
		t.Status = Revision
		pr.Revisions++
		chain.Emit("RevisionRequested", "id", itoa(t.ID), "contributor", t.Contributor.String())
	case "reject":
		s.Decision = "reject"
		pr.Rejections++
		chain.Emit("WorkRejected", "id", itoa(t.ID), "contributor", t.Contributor.String())
		reopen(t)
	default:
		panic("decision must be approve, revise or reject")
	}
}

/* ---------------- helpers ---------------- */

func bump(cs []Count, name string) []Count {
	for i := range cs {
		if cs[i].Name == name {
			cs[i].Count++
			return cs
		}
	}
	return append(cs, Count{Name: name, Count: 1})
}

func contains(xs []string, x string) bool {
	for _, v := range xs {
		if v == x {
			return true
		}
	}
	return false
}

func containsInt(xs []int, x int) bool {
	for _, v := range xs {
		if v == x {
			return true
		}
	}
	return false
}

// splitList splits a comma-separated list, lowercases and de-duplicates it.
func splitList(s string, max int) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		p := strings.ToLower(strings.TrimSpace(part))
		if p == "" || contains(out, p) {
			continue
		}
		if len(p) > 32 {
			panic("each item must be at most 32 characters")
		}
		out = append(out, p)
	}
	if len(out) > max {
		panic("too many items")
	}
	return out
}

func validURL(u string) bool {
	return (strings.HasPrefix(u, "https://") || strings.HasPrefix(u, "http://")) && len(u) <= 300 && !strings.ContainsAny(u, " \n")
}

func splitURLs(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		u := strings.TrimSpace(part)
		if u == "" {
			continue
		}
		if !validURL(u) {
			panic("links must be http(s) URLs")
		}
		out = append(out, u)
	}
	if len(out) > 5 {
		panic("too many links")
	}
	return out
}

func parseEvidence(s string) []Evidence {
	var out []Evidence
	for _, line := range strings.Split(s, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		kind, url := "other", line
		if i := strings.Index(line, "|"); i >= 0 {
			kind, url = strings.TrimSpace(line[:i]), strings.TrimSpace(line[i+1:])
		}
		if !contains(evidenceKinds, kind) {
			panic("unknown evidence kind")
		}
		if !validURL(url) {
			panic("evidence must be http(s) links")
		}
		out = append(out, Evidence{Kind: kind, URL: url})
	}
	if len(out) == 0 {
		panic("add at least one evidence link")
	}
	if len(out) > MaxEvidence {
		panic("at most 5 evidence links")
	}
	return out
}
