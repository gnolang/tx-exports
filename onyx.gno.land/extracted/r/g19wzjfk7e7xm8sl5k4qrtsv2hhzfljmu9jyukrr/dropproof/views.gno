package dropproof

import (
	"strconv"
	"strings"
	"time"
)

// ---------------------------------------------------------------------------
// Read API. These are plain (non-crossing) functions: the web app calls them
// with a free vm/qeval query, and other realms can import this package and
// call them directly.

// ProjectCount returns how many projects have been created.
func ProjectCount() int {
	return nextID - 1
}

// TotalHeld returns the ugnot currently locked in escrow across all projects.
func TotalHeld() int64 {
	return totalHeld
}

// MilestoneState returns the state of one milestone, or "" if it does not
// exist. Other realms can use it to gate features on delivered work.
func MilestoneState(projectID, milestone int) string {
	v := projects.Get(projectKey(projectID))
	if v == nil {
		return ""
	}
	p := v.(*Project)
	if milestone < 0 || milestone >= len(p.Milestones) {
		return ""
	}
	return p.Milestones[milestone].State
}

// LatestHash returns the SHA-256 of the newest file submitted for a
// milestone, or "" if nothing was submitted.
func LatestHash(projectID, milestone int) string {
	v := projects.Get(projectKey(projectID))
	if v == nil {
		return ""
	}
	p := v.(*Project)
	if milestone < 0 || milestone >= len(p.Milestones) {
		return ""
	}
	subs := p.Milestones[milestone].Submissions
	if len(subs) == 0 {
		return ""
	}
	return subs[len(subs)-1].SHA256
}

// GetProjectJSON returns one project with milestones, submissions,
// disputes and its activity log as JSON, or "null" if it does not exist.
func GetProjectJSON(projectID int) string {
	v := projects.Get(projectKey(projectID))
	if v == nil {
		return "null"
	}
	return v.(*Project).json(true)
}

// ListProjectsJSON returns, as a JSON array, every project where addr is the
// client, the freelancer or the arbiter, newest first, without activity logs.
func ListProjectsJSON(addr address) string {
	var b strings.Builder
	b.WriteString("[")
	v := byAddress.Get(addr.String())
	if v != nil {
		ids := v.([]int)
		for i := len(ids) - 1; i >= 0; i-- {
			if i != len(ids)-1 {
				b.WriteString(",")
			}
			b.WriteString(mustProject(ids[i]).json(false))
		}
	}
	b.WriteString("]")
	return b.String()
}

// StatsJSON returns realm-wide totals as JSON.
func StatsJSON() string {
	return "{" +
		jnum("projects", int64(ProjectCount())) + "," +
		jnum("held", totalHeld) + "," +
		jnum("paidOut", totalPaid) + "," +
		jnum("now", time.Now().Unix()) + "}"
}

// ---------------------------------------------------------------------------
// JSON encoding. Field names are camelCase for the web app; amounts are in
// ugnot; times are Unix seconds (0 when not set).

func (p *Project) json(withEvents bool) string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(jnum("id", int64(p.ID)) + ",")
	b.WriteString(jstr("title", p.Title) + ",")
	b.WriteString(jstr("description", p.Description) + ",")
	b.WriteString(jstr("client", p.Client.String()) + ",")
	b.WriteString(jstr("freelancer", p.Freelancer.String()) + ",")
	b.WriteString(jstr("arbiter", p.Arbiter.String()) + ",")
	b.WriteString(jnum("reviewWindow", int64(p.ReviewWindow/time.Second)) + ",")
	b.WriteString(jstr("status", p.Status) + ",")
	b.WriteString(jtime("createdAt", p.CreatedAt) + ",")
	b.WriteString(jtime("acceptedAt", p.AcceptedAt) + ",")
	b.WriteString(`"milestones":[`)
	for i, m := range p.Milestones {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(m.json())
	}
	b.WriteString("]")
	if withEvents {
		b.WriteString(`,"events":[`)
		for i, e := range p.Events {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(e.json())
		}
		b.WriteString("]")
	}
	b.WriteString("}")
	return b.String()
}

func (m *Milestone) json() string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(jnum("index", int64(m.Index)) + ",")
	b.WriteString(jstr("title", m.Title) + ",")
	b.WriteString(jnum("amount", m.Amount) + ",")
	b.WriteString(jnum("deadline", int64(m.Deadline/time.Second)) + ",")
	b.WriteString(jstr("state", m.State) + ",")
	b.WriteString(jtime("fundedAt", m.FundedAt) + ",")
	b.WriteString(jtime("dueAt", m.DueAt) + ",")
	b.WriteString(jtime("reviewEndsAt", m.ReviewEndsAt) + ",")
	b.WriteString(jnum("revisions", int64(m.Revisions)) + ",")
	b.WriteString(jnum("toFreelancer", m.ToFreelancer) + ",")
	b.WriteString(jnum("toClient", m.ToClient) + ",")
	b.WriteString(jtime("closedAt", m.ClosedAt) + ",")
	b.WriteString(`"submissions":[`)
	for i, s := range m.Submissions {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{" +
			jstr("fileName", s.FileName) + "," +
			jstr("sha256", s.SHA256) + "," +
			jnum("size", s.Size) + "," +
			jstr("reference", s.Reference) + "," +
			jstr("note", s.Note) + "," +
			jtime("submittedAt", s.SubmittedAt) + "," +
			jnum("height", s.Height) + "}")
	}
	b.WriteString("],")
	if m.Dispute == nil {
		b.WriteString(`"dispute":null`)
	} else {
		d := m.Dispute
		b.WriteString(`"dispute":{` +
			jstr("openedBy", d.OpenedBy.String()) + "," +
			jstr("reason", d.Reason) + "," +
			jtime("openedAt", d.OpenedAt) + "," +
			jbool("hasOffer", d.HasOffer) + "," +
			jstr("offerBy", d.OfferBy.String()) + "," +
			jnum("offerToFreelancer", d.OfferToFree) + "}")
	}
	b.WriteString("}")
	return b.String()
}

func (e *Event) json() string {
	return "{" +
		jnum("seq", int64(e.Seq)) + "," +
		jstr("kind", e.Kind) + "," +
		jstr("actor", e.Actor.String()) + "," +
		jnum("milestone", int64(e.Milestone)) + "," +
		jnum("amount", e.Amount) + "," +
		jstr("detail", e.Detail) + "," +
		jtime("time", e.Time) + "," +
		jnum("height", e.Height) + "}"
}

func jstr(k, v string) string   { return quote(k) + ":" + quote(v) }
func jnum(k string, v int64) string { return quote(k) + ":" + strconv.FormatInt(v, 10) }

func jbool(k string, v bool) string {
	if v {
		return quote(k) + ":true"
	}
	return quote(k) + ":false"
}

func jtime(k string, t time.Time) string {
	if t.IsZero() {
		return jnum(k, 0)
	}
	return jnum(k, t.Unix())
}

// quote encodes s as a JSON string. Inputs are already free of control
// characters other than newline and tab, but every one is escaped anyway.
func quote(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20 || c == 0x7f:
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
