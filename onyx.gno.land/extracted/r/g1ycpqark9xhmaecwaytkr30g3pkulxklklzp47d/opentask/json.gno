package opentask

// Read-only getters that return JSON for the website. List getters return
// light summaries; detail getters return everything. Field names match
// web/lib/types.ts.

import (
	"strconv"
	"strings"
)

// GetProjects returns every project.
func GetProjects() string {
	parts := make([]string, 0, len(projects))
	for _, p := range projects {
		parts = append(parts, projectJSON(p))
	}
	return arr(parts)
}

// GetProject returns one project.
func GetProject(id int) string { return projectJSON(getProject(id)) }

// GetTasks returns opportunity summaries. status "" matches every status;
// projectID -1 matches every project.
func GetTasks(status string, projectID int) string {
	parts := []string{}
	for _, t := range tasks {
		if status != "" && string(t.Status) != status {
			continue
		}
		if projectID >= 0 && t.ProjectID != projectID {
			continue
		}
		parts = append(parts, taskJSON(t, false))
	}
	return arr(parts)
}

// GetTask returns one opportunity with its applications and submissions.
func GetTask(id int) string { return taskJSON(getTask(id), true) }

// GetContributions returns verified records. contributor "" matches all.
func GetContributions(contributor string) string {
	parts := []string{}
	for _, c := range contributions {
		if contributor != "" && c.Contributor.String() != contributor {
			continue
		}
		parts = append(parts, contributionJSON(c))
	}
	return arr(parts)
}

// GetContribution returns one verified record.
func GetContribution(id int) string {
	if id < 0 || id >= len(contributions) {
		panic("contribution not found")
	}
	return contributionJSON(contributions[id])
}

// GetProfile returns a contributor profile. Unknown addresses get an empty
// profile rather than an error.
func GetProfile(addr string) string {
	pr, ok := getProfile(address(addr))
	if !ok {
		pr = &Profile{Address: address(addr)}
	}
	return profileJSON(pr)
}

// GetContributors returns every profile that has set a handle, applied,
// submitted work or holds a task: the talent directory.
func GetContributors() string {
	parts := []string{}
	profiles.Iterate("", "", func(_ string, v any) bool {
		pr := v.(*Profile)
		if pr.Handle != "" || pr.Submissions > 0 || pr.ActiveTasks > 0 || pr.ApplicationsIn > 0 {
			parts = append(parts, profileJSON(pr))
		}
		return false
	})
	return arr(parts)
}

/* ---------------- encoders ---------------- */

func projectJSON(p *Project) string {
	admins := make([]string, 0, len(p.Admins))
	for _, a := range p.Admins {
		admins = append(admins, str(a.String()))
	}
	return obj(
		kv("id", num(p.ID)),
		kv("name", str(p.Name)),
		kv("description", str(p.Description)),
		kv("logoURL", str(p.LogoURL)),
		kv("links", strs(p.Links)),
		kv("owner", str(p.Owner.String())),
		kv("admins", arr(admins)),
		kv("createdAt", num64(p.CreatedAt)),
	)
}

func taskJSON(t *Task, full bool) string {
	submittedAt := int64(0)
	if s := t.lastSubmission(); s != nil {
		submittedAt = s.CreatedAt
	}
	fields := []string{
		kv("id", num(t.ID)),
		kv("projectId", num(t.ProjectID)),
		kv("title", str(t.Title)),
		kv("category", str(t.Category)),
		kv("skills", strs(t.Skills)),
		kv("reward", str(t.Reward)),
		kv("deadline", num64(t.Deadline)),
		kv("overdue", boolean(t.Overdue())),
		kv("mode", str(t.Mode)),
		kv("status", str(string(t.Status))),
		kv("contributor", str(t.Contributor.String())),
		kv("contribution", num(t.Contribution)),
		kv("applicants", num(pendingApplications(t))),
		kv("createdAt", num64(t.CreatedAt)),
		kv("assignedAt", num64(t.AssignedAt)),
		kv("submittedAt", num64(submittedAt)),
	}
	if full {
		apps := make([]string, 0, len(t.Applications))
		for _, a := range t.Applications {
			apps = append(apps, obj(
				kv("applicant", str(a.Applicant.String())),
				kv("note", str(a.Note)),
				kv("status", str(a.Status)),
				kv("createdAt", num64(a.CreatedAt)),
			))
		}
		subs := make([]string, 0, len(t.Submissions))
		for _, s := range t.Submissions {
			subs = append(subs, obj(
				kv("contributor", str(s.Contributor.String())),
				kv("evidence", evidenceJSON(s.Evidence)),
				kv("note", str(s.Note)),
				kv("createdAt", num64(s.CreatedAt)),
				kv("decision", str(s.Decision)),
				kv("reviewer", str(s.Reviewer.String())),
				kv("feedback", str(s.Feedback)),
				kv("reviewedAt", num64(s.ReviewedAt)),
			))
		}
		fields = append(fields,
			kv("description", str(t.Description)),
			kv("requirements", str(t.Requirements)),
			kv("instructions", str(t.Instructions)),
			kv("applications", arr(apps)),
			kv("submissions", arr(subs)),
		)
	}
	return obj(fields...)
}

func pendingApplications(t *Task) int {
	n := 0
	for _, a := range t.Applications {
		if a.Status == "pending" {
			n++
		}
	}
	return n
}

func evidenceJSON(ev []Evidence) string {
	parts := make([]string, 0, len(ev))
	for _, e := range ev {
		parts = append(parts, obj(kv("kind", str(e.Kind)), kv("url", str(e.URL))))
	}
	return arr(parts)
}

func contributionJSON(c *Contribution) string {
	return obj(
		kv("id", num(c.ID)),
		kv("taskId", num(c.TaskID)),
		kv("projectId", num(c.ProjectID)),
		kv("contributor", str(c.Contributor.String())),
		kv("title", str(c.Title)),
		kv("category", str(c.Category)),
		kv("skills", strs(c.Skills)),
		kv("evidence", evidenceJSON(c.Evidence)),
		kv("approvedBy", str(c.ApprovedBy.String())),
		kv("feedback", str(c.Feedback)),
		kv("createdAt", num64(c.CreatedAt)),
	)
}

func profileJSON(pr *Profile) string {
	ids := make([]string, 0, len(pr.Contributions))
	for _, id := range pr.Contributions {
		ids = append(ids, num(id))
	}
	projs := make([]string, 0, len(pr.Projects))
	for _, id := range pr.Projects {
		projs = append(projs, num(id))
	}
	return obj(
		kv("address", str(pr.Address.String())),
		kv("handle", str(pr.Handle)),
		kv("headline", str(pr.Headline)),
		kv("skills", strs(pr.Skills)),
		kv("interests", strs(pr.Interests)),
		kv("joinedAt", num64(pr.JoinedAt)),
		kv("contributions", arr(ids)),
		kv("projects", arr(projs)),
		kv("provenSkills", counts(pr.ProvenSkills)),
		kv("categories", counts(pr.Categories)),
		kv("submissions", num(pr.Submissions)),
		kv("revisions", num(pr.Revisions)),
		kv("rejections", num(pr.Rejections)),
		kv("activeTasks", num(pr.ActiveTasks)),
		kv("applications", num(pr.ApplicationsIn)),
	)
}

func counts(cs []Count) string {
	parts := make([]string, 0, len(cs))
	for _, c := range cs {
		parts = append(parts, kv(c.Name, num(c.Count)))
	}
	return "{" + strings.Join(parts, ",") + "}"
}

func strs(xs []string) string {
	parts := make([]string, 0, len(xs))
	for _, x := range xs {
		parts = append(parts, str(x))
	}
	return arr(parts)
}

func arr(parts []string) string   { return "[" + strings.Join(parts, ",") + "]" }
func obj(fields ...string) string { return "{" + strings.Join(fields, ",") + "}" }
func kv(k, v string) string       { return str(k) + ":" + v }
func num(i int) string            { return strconv.Itoa(i) }
func num64(i int64) string        { return strconv.FormatInt(i, 10) }
func boolean(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// str encodes s as a JSON string. strconv.Quote is close to JSON but emits
// Go-only escapes (\x.., \a, \v) for some control bytes, so encode by hand.
func str(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				h := strconv.FormatInt(int64(r), 16)
				b.WriteString(`\u` + strings.Repeat("0", 4-len(h)) + h)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
