package beacon

import (
	"chain"
	"time"

	"gno.land/p/nt/avl/v0"
)

// ---- Pages ----

// CreatePage registers a new status page. The caller becomes its owner.
// components is a comma-separated list, e.g. "API, Realm, Frontend".
func CreatePage(cur realm, slug, name, description, components string) {
	caller := cur.Previous().Address()
	if !validSlug(slug) {
		panic("beacon: slug must be 2-32 chars of a-z, 0-9 or -")
	}
	if pages.Has(slug) {
		panic("beacon: page already exists: " + slug)
	}
	now := time.Now()
	p := &Page{
		Slug:        slug,
		Name:        cleanText(name, maxNameLen, "name"),
		Description: trimMax(description, maxTextLen),
		Owner:       caller,
		Subscribers: avl.NewTree(),
		CreatedAt:   now,
	}
	for _, c := range splitList(components) {
		p.addComponent(c, now)
	}
	pages.Set(slug, p)
	chain.Emit("PageCreated", "slug", slug, "owner", caller.String())
}

// UpdatePage changes a page's display name and description (owner only).
func UpdatePage(cur realm, slug, name, description string) {
	p := mustPage(slug)
	if cur.Previous().Address() != p.Owner {
		panic("beacon: only the owner can edit the page")
	}
	p.Name = cleanText(name, maxNameLen, "name")
	p.Description = trimMax(description, maxTextLen)
}

// TransferOwnership hands the page to a new owner (owner only).
func TransferOwnership(cur realm, slug string, newOwner address) {
	p := mustPage(slug)
	if cur.Previous().Address() != p.Owner {
		panic("beacon: only the owner can transfer the page")
	}
	if !newOwner.IsValid() {
		panic("beacon: invalid address")
	}
	p.Owner = newOwner
	chain.Emit("OwnershipTransferred", "slug", slug, "owner", newOwner.String())
}

// AddMaintainer lets another user or realm manage the page (owner only).
// Pass a realm's address to let that realm report its own health.
func AddMaintainer(cur realm, slug string, who address) {
	p := mustPage(slug)
	if cur.Previous().Address() != p.Owner {
		panic("beacon: only the owner can add maintainers")
	}
	if !who.IsValid() {
		panic("beacon: invalid address")
	}
	if p.canManage(who) {
		panic("beacon: already a maintainer")
	}
	if len(p.Maintainers) >= maxMaintainer {
		panic("beacon: too many maintainers")
	}
	p.Maintainers = append(p.Maintainers, who)
}

// RemoveMaintainer revokes a maintainer (owner only).
func RemoveMaintainer(cur realm, slug string, who address) {
	p := mustPage(slug)
	if cur.Previous().Address() != p.Owner {
		panic("beacon: only the owner can remove maintainers")
	}
	for i, m := range p.Maintainers {
		if m == who {
			p.Maintainers = append(p.Maintainers[:i], p.Maintainers[i+1:]...)
			return
		}
	}
	panic("beacon: not a maintainer")
}

// ---- Components ----

// AddComponent adds a tracked component (maintainers).
func AddComponent(cur realm, slug, name string) {
	p := mustPage(slug)
	p.mustManage(cur.Previous().Address())
	p.addComponent(name, time.Now())
}

// RemoveComponent stops tracking a component (maintainers).
func RemoveComponent(cur realm, slug, name string) {
	p := mustPage(slug)
	p.mustManage(cur.Previous().Address())
	for i, c := range p.Components {
		if c.Name == name {
			p.Components = append(p.Components[:i], p.Components[i+1:]...)
			return
		}
	}
	panic("beacon: unknown component " + name)
}

// SetStatus sets one component's current status (maintainers).
// status: operational | maintenance | degraded | partial_outage | major_outage
func SetStatus(cur realm, slug, component, status string) {
	p := mustPage(slug)
	p.mustManage(cur.Previous().Address())
	if _, ok := statusRank[status]; !ok {
		panic("beacon: invalid status " + status)
	}
	c := p.mustComponent(component)
	c.Status = status
	c.UpdatedAt = time.Now()
	chain.Emit("StatusChanged", "slug", slug, "component", component, "status", status)
}

// EnableHeartbeat turns on the watchdog for a component: if no Heartbeat
// arrives within ttlSeconds, the component is shown as a stale major outage.
// ttlSeconds = 0 disables it (maintainers).
func EnableHeartbeat(cur realm, slug, component string, ttlSeconds int) {
	p := mustPage(slug)
	p.mustManage(cur.Previous().Address())
	if ttlSeconds < 0 || ttlSeconds > 30*24*3600 {
		panic("beacon: ttl out of range")
	}
	c := p.mustComponent(component)
	c.HeartbeatTTL = time.Duration(ttlSeconds) * time.Second
	c.LastHeartbeat = time.Now()
}

// Heartbeat reports "I am alive" for a component. Meant to be called by a
// bot or another realm that is a maintainer of the page.
func Heartbeat(cur realm, slug, component string) {
	p := mustPage(slug)
	p.mustManage(cur.Previous().Address())
	c := p.mustComponent(component)
	if c.HeartbeatTTL == 0 {
		panic("beacon: heartbeat not enabled for " + component)
	}
	c.LastHeartbeat = time.Now()
}

// ---- Incidents ----

// OpenIncident starts an incident and sets the affected components to
// severity. affected is a comma-separated list of component names.
// Returns the incident ID.
func OpenIncident(cur realm, slug, title, severity, affected, message string) int {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	p.mustManage(caller)
	if statusRank[severity] == 0 {
		panic("beacon: severity must be maintenance, degraded, partial_outage or major_outage")
	}
	comps := splitList(affected)
	if len(comps) == 0 {
		panic("beacon: at least one affected component is required")
	}
	now := time.Now()
	for _, name := range comps {
		c := p.mustComponent(name)
		c.Status = severity
		c.UpdatedAt = now
	}
	inc := &Incident{
		ID:        len(p.Incidents) + 1,
		Title:     cleanText(title, maxNameLen*2, "title"),
		Severity:  severity,
		Affected:  comps,
		Phase:     Investigating,
		StartedAt: now,
		Updates: []Update{{
			Phase: Investigating, Message: cleanText(message, maxTextLen, "message"),
			Author: caller, At: now,
		}},
	}
	p.Incidents = append(p.Incidents, inc)
	pushFeed(feedItem{slug, inc.ID, Investigating, inc.Title, now})
	chain.Emit("IncidentOpened", "slug", slug, "title", inc.Title, "severity", severity)
	return inc.ID
}

// PostUpdate adds a timeline update to an open incident. Posting with
// phase "resolved" closes it and returns its components to operational
// (unless another open incident still affects them).
func PostUpdate(cur realm, slug string, id int, phase, message string) {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	p.mustManage(caller)
	if !phaseValid[phase] {
		panic("beacon: phase must be investigating, identified, monitoring or resolved")
	}
	inc := p.mustIncident(id)
	if !inc.Open() {
		panic("beacon: incident already resolved")
	}
	now := time.Now()
	inc.Updates = append(inc.Updates, Update{
		Phase: phase, Message: cleanText(message, maxTextLen, "message"),
		Author: caller, At: now,
	})
	inc.Phase = phase
	if phase == Resolved {
		inc.ResolvedAt = now
		p.recomputeAfterResolve(inc, now)
	}
	pushFeed(feedItem{slug, id, phase, inc.Title, now})
	chain.Emit("IncidentUpdated", "slug", slug, "phase", phase)
}

// ---- Subscriptions ----

// Subscribe follows a page; it then shows on your dashboard at /u/<address>.
func Subscribe(cur realm, slug string) {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	key := caller.String()
	if p.Subscribers.Has(key) {
		panic("beacon: already subscribed")
	}
	p.Subscribers.Set(key, true)
	var t *avl.Tree
	if v := userSubs.Get(key); v != nil {
		t = v.(*avl.Tree)
	} else {
		t = avl.NewTree()
		userSubs.Set(key, t)
	}
	t.Set(slug, true)
}

// Unsubscribe stops following a page.
func Unsubscribe(cur realm, slug string) {
	caller := cur.Previous().Address()
	p := mustPage(slug)
	key := caller.String()
	if _, ok := p.Subscribers.Remove(key); !ok {
		panic("beacon: not subscribed")
	}
	if v := userSubs.Get(key); v != nil {
		v.(*avl.Tree).Remove(slug)
	}
}

// ---- Read API (for other realms and frontends) ----

// OverallStatus returns the worst current status across a page's components.
func OverallStatus(slug string) string {
	return mustPage(slug).Overall(time.Now())
}

// ComponentStatus returns a component's effective status (stale
// heartbeats count as major_outage).
func ComponentStatus(slug, component string) string {
	s, _ := mustPage(slug).mustComponent(component).effectiveStatus(time.Now())
	return s
}

// ComponentUptime returns 30-day uptime in basis points (9987 = 99.87%).
func ComponentUptime(slug, component string) int {
	p := mustPage(slug)
	p.mustComponent(component)
	return p.Uptime(component, time.Now())
}

// OpenIncidentCount returns how many incidents are currently open on a page.
func OpenIncidentCount(slug string) int {
	n := 0
	for _, inc := range mustPage(slug).Incidents {
		if inc.Open() {
			n++
		}
	}
	return n
}

// IsOperational is a one-call health check for other realms.
func IsOperational(slug string) bool {
	return OverallStatus(slug) == Operational
}

// ---- internal ----

func (p *Page) addComponent(name string, now time.Time) {
	name = cleanText(name, maxNameLen, "component name")
	for _, r := range name {
		if r == ',' {
			panic("beacon: component names cannot contain commas")
		}
	}
	if p.component(name) != nil {
		panic("beacon: duplicate component " + name)
	}
	if len(p.Components) >= maxComponents {
		panic("beacon: too many components")
	}
	p.Components = append(p.Components, &Component{Name: name, Status: Operational, UpdatedAt: now})
}

func (p *Page) recomputeAfterResolve(resolved *Incident, now time.Time) {
	for _, name := range resolved.Affected {
		c := p.component(name)
		if c == nil {
			continue // component removed meanwhile
		}
		worst := Operational
		for _, other := range p.Incidents {
			if other.Open() && other.affects(name) && statusRank[other.Severity] > statusRank[worst] {
				worst = other.Severity
			}
		}
		c.Status = worst
		c.UpdatedAt = now
	}
}

func trimMax(s string, max int) string {
	if len(s) > max {
		panic("beacon: text too long")
	}
	return s
}
