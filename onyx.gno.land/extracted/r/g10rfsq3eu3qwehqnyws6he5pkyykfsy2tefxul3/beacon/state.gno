// Package beacon is an on-chain status page for Gno.land projects.
//
// Anyone can create a status page. Its maintainers, who can be users or other
// realms, report component health, open incidents and post updates. Realms can
// send heartbeats so a component that goes quiet shows up as "stale" with no
// manual work. Users subscribe to the pages they depend on and get a personal
// dashboard. Everything is rendered natively in gnoweb.
package beacon

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Component status values, ordered from best to worst.
const (
	Operational   = "operational"
	Maintenance   = "maintenance"
	Degraded      = "degraded"
	PartialOutage = "partial_outage"
	MajorOutage   = "major_outage"
)

// Incident phases.
const (
	Investigating = "investigating"
	Identified    = "identified"
	Monitoring    = "monitoring"
	Resolved      = "resolved"
)

const (
	maxSlugLen    = 32
	maxNameLen    = 64
	maxTextLen    = 1000
	maxComponents = 20
	maxMaintainer = 10
	uptimeDays    = 30
	day           = 24 * time.Hour
)

var statusRank = map[string]int{
	Operational:   0,
	Maintenance:   1,
	Degraded:      2,
	PartialOutage: 3,
	MajorOutage:   4,
}

var phaseValid = map[string]bool{
	Investigating: true, Identified: true, Monitoring: true, Resolved: true,
}

// Component is one tracked piece of a project (an API, a realm, a frontend...).
type Component struct {
	Name      string
	Status    string
	UpdatedAt time.Time
	// Heartbeat watchdog. HeartbeatTTL == 0 means disabled.
	HeartbeatTTL  time.Duration
	LastHeartbeat time.Time
}

// Update is one timeline entry on an incident.
type Update struct {
	Phase   string
	Message string
	Author  address
	At      time.Time
}

// Incident is an outage or degradation with a timeline of updates.
type Incident struct {
	ID         int
	Title      string
	Severity   string // one of the component status values (not operational)
	Affected   []string
	Phase      string
	Updates    []Update
	StartedAt  time.Time
	ResolvedAt time.Time // zero while open
}

func (i *Incident) Open() bool { return i.Phase != Resolved }

// Page is a project's status page.
type Page struct {
	Slug        string
	Name        string
	Description string
	Owner       address
	Maintainers []address
	Components  []*Component
	Incidents   []*Incident // in creation order; ID = index+1
	Subscribers *avl.Tree   // address string -> true
	CreatedAt   time.Time
}

var (
	pages    = avl.NewTree() // slug -> *Page
	userSubs = avl.NewTree() // address string -> *avl.Tree(slug -> true)
	feed     []feedItem      // global recent activity, newest last
	maxFeed  = 50
)

type feedItem struct {
	Slug  string
	ID    int
	Phase string
	Title string
	At    time.Time
}

func pushFeed(f feedItem) {
	feed = append(feed, f)
	if len(feed) > maxFeed {
		feed = feed[len(feed)-maxFeed:]
	}
}

// ---- helpers ----

func mustPage(slug string) *Page {
	v := pages.Get(slug)
	if v == nil {
		panic("beacon: unknown page " + slug)
	}
	return v.(*Page)
}

func (p *Page) canManage(a address) bool {
	if a == p.Owner {
		return true
	}
	for _, m := range p.Maintainers {
		if m == a {
			return true
		}
	}
	return false
}

func (p *Page) mustManage(a address) {
	if !p.canManage(a) {
		panic("beacon: " + a.String() + " is not a maintainer of " + p.Slug)
	}
}

func (p *Page) component(name string) *Component {
	for _, c := range p.Components {
		if c.Name == name {
			return c
		}
	}
	return nil
}

func (p *Page) mustComponent(name string) *Component {
	c := p.component(name)
	if c == nil {
		panic("beacon: unknown component " + name)
	}
	return c
}

func (p *Page) mustIncident(id int) *Incident {
	if id < 1 || id > len(p.Incidents) {
		panic("beacon: unknown incident")
	}
	return p.Incidents[id-1]
}

// effectiveStatus folds in the heartbeat watchdog: a component whose
// heartbeat expired is reported as major_outage ("stale").
func (c *Component) effectiveStatus(now time.Time) (string, bool) {
	if c.HeartbeatTTL > 0 && !c.LastHeartbeat.IsZero() && now.Sub(c.LastHeartbeat) > c.HeartbeatTTL {
		return MajorOutage, true
	}
	return c.Status, false
}

// Overall is the worst effective status across all components.
func (p *Page) Overall(now time.Time) string {
	worst := Operational
	for _, c := range p.Components {
		s, _ := c.effectiveStatus(now)
		if statusRank[s] > statusRank[worst] {
			worst = s
		}
	}
	return worst
}

func (i *Incident) affects(comp string) bool {
	for _, a := range i.Affected {
		if a == comp {
			return true
		}
	}
	return false
}

// worstOnDay returns the worst incident severity affecting comp during
// [start, start+day).
func (p *Page) worstOnDay(comp string, start, now time.Time) string {
	end := start.Add(day)
	worst := Operational
	for _, inc := range p.Incidents {
		if !inc.affects(comp) {
			continue
		}
		iEnd := inc.ResolvedAt
		if inc.Open() {
			iEnd = now
		}
		if inc.StartedAt.Before(end) && !iEnd.Before(start) {
			if statusRank[inc.Severity] > statusRank[worst] {
				worst = inc.Severity
			}
		}
	}
	return worst
}

// Uptime returns the percentage (x100, e.g. 9987 = 99.87%) of the last
// uptimeDays during which comp was not in an outage. Partial outages count
// as half downtime, major outages as full downtime. Maintenance and
// degraded performance do not count against uptime.
func (p *Page) Uptime(comp string, now time.Time) int {
	window := time.Duration(uptimeDays) * day
	from := now.Add(-window)
	var down time.Duration
	for _, inc := range p.Incidents {
		if !inc.affects(comp) {
			continue
		}
		w := 0
		if inc.Severity == MajorOutage {
			w = 2
		} else if inc.Severity == PartialOutage {
			w = 1
		}
		if w == 0 {
			continue
		}
		s := inc.StartedAt
		e := inc.ResolvedAt
		if inc.Open() {
			e = now
		}
		if s.Before(from) {
			s = from
		}
		if !e.After(s) {
			continue
		}
		down += e.Sub(s) * time.Duration(w) / 2
	}
	if down > window {
		down = window
	}
	return int(10000 - int64(down)*10000/int64(window))
}

func validSlug(s string) bool {
	if len(s) < 2 || len(s) > maxSlugLen {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}

func cleanText(s string, max int, field string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("beacon: " + field + " is required")
	}
	if len(s) > max {
		panic("beacon: " + field + " is too long")
	}
	return s
}

func splitList(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}
