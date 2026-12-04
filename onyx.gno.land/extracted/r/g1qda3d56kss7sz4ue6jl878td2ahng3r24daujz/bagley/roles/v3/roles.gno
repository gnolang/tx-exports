package roles

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"time"
)

type project struct {
	owner   address
	version int64
	members map[address]string
}
type consent struct {
	owner       address
	projectID   string
	beneficiary address
	role        string
	deadline    int64
	coordinator string
	version     int64
	consumed    bool
	revoked     bool
}

var projects = make(map[string]*project)
var consents = make(map[string]*consent)

func direct(cur realm) address {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().IsUserCall(), "direct user call required")
	return cur.Previous().Address()
}
func RegisterProject(cur realm, id string) {
	owner := direct(cur)
	terms.Require(terms.Project(id), "invalid project ID")
	terms.Require(projects[id] == nil, "project ID is taken")
	projects[id] = &project{owner: owner, version: 1, members: make(map[address]string)}
}
func Owner(id string) address {
	p := projects[id]
	if p == nil {
		return ""
	}
	return p.owner
}
func Version(id string) int64 {
	p := projects[id]
	if p == nil {
		return 0
	}
	return p.version
}
func RoleOf(id string, member address) string {
	p := projects[id]
	if p == nil {
		return ""
	}
	return p.members[member]
}
func Authorize(cur realm, digest, id string, beneficiary address, role string, deadline, version int64) {
	caller := direct(cur)
	p := projects[id]
	terms.Require(p != nil && p.owner == caller, "only the project owner")
	terms.Require(p.version == version, "project changed; create a new agreement")
	terms.Require(len(digest) == 64 && terms.Address(string(beneficiary)) && terms.Role(role), "invalid authorization")
	terms.Require(deadline > time.Now().UnixMilli() && deadline <= time.Now().UnixMilli()+terms.MaxLifetime, "invalid expiry")
	consents[string(caller)+digest] = &consent{owner: caller, projectID: id, beneficiary: beneficiary, role: role, deadline: deadline, coordinator: "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3", version: version}
}
func Revoke(cur realm, digest string) {
	caller := direct(cur)
	c := consents[string(caller)+digest]
	terms.Require(c != nil && !c.consumed, "no live permission approval")
	c.revoked = true
}
func CanGrant(digest, id string, owner, beneficiary address, role string, deadline, version int64, coordinator string) bool {
	c := consents[string(owner)+digest]
	p := projects[id]
	return c != nil && p != nil && !c.revoked && !c.consumed && c.projectID == id && c.beneficiary == beneficiary && c.role == role && c.deadline == deadline && c.version == version && p.version == version && p.owner == owner && c.coordinator == coordinator && time.Now().UnixMilli() < deadline
}
func Grant(cur realm, digest, id string, owner, beneficiary address, role string, deadline, version int64) {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(CanGrant(digest, id, owner, beneficiary, role, deadline, version, cur.Previous().PkgPath()), "permission not authorized")
	consents[string(owner)+digest].consumed = true
	p := projects[id]
	p.members[beneficiary] = role
	p.version++
}

// Independent owner mutation deliberately invalidates outstanding state snapshots.
func SetRole(cur realm, id string, member address, role string) {
	caller := direct(cur)
	p := projects[id]
	terms.Require(p != nil && p.owner == caller, "only the project owner")
	terms.Require(terms.Address(string(member)) && (terms.Role(role) || role == ""), "invalid role")
	p.members[member] = role
	p.version++
}
func Render(path string) string {
	return "# Bagley · Project permissions\n\nA working membership realm. Owners register projects and authorize exact role changes. Independent changes invalidate outstanding agreement snapshots.\n\n[Protocol](../coordinator/v1)"
}
