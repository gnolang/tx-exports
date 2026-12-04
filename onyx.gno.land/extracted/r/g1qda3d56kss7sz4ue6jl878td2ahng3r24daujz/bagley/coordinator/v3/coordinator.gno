// Bagley: fixed, reviewed dispatch to three independently authorizing realms.
package coordinator

import (
	"chain/runtime"
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/escrow/v3"
	"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/publications/v3"
	"gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/roles/v3"
	"strconv"
	"strings"
	"time"
)

const protocolPath = "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3"

type agreement struct {
	id             string
	title          string
	description    string
	sponsor        address
	contributor    address
	projectOwner   address
	curator        address
	project        string
	role           string
	amount         int64
	deadline       int64
	version        int64
	digest         string
	createdAt      int64
	approvals      map[address]bool
	executed       bool
	cancelled      bool
	receiptHeight  int64
	projectVersion int64
	curatorEpoch   int64
}

var agreements = make(map[string]*agreement)
var count int64

func direct(cur realm) address {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().IsUserCall(), "direct user call required")
	return cur.Previous().Address()
}
func get(id string) *agreement {
	a := agreements[id]
	terms.Require(a != nil, "agreement not found")
	return a
}
func live(a *agreement) {
	terms.Require(!a.executed && !a.cancelled, "agreement is closed")
	terms.Require(time.Now().UnixMilli() < a.deadline, "agreement expired")
}
func validate(a *agreement) {
	terms.Require(len(strings.TrimSpace(a.title)) > 0 && len(a.title) <= 80 && len(a.description) <= 500, "invalid title or description")
	terms.Require(terms.Address(string(a.contributor)) && terms.Address(string(a.projectOwner)) && terms.Address(string(a.curator)), "invalid participant address")
	terms.Require(a.sponsor != a.projectOwner && a.sponsor != a.curator && a.projectOwner != a.curator, "three distinct approvers required")
	terms.Require(terms.Project(a.project) && terms.Role(a.role), "invalid project or role")
	terms.Require(roles.Owner(a.project) == a.projectOwner, "register the project with its owner first")
	terms.Require(a.amount > 0 && a.amount <= terms.MaxAmount, "invalid amount")
	terms.Require(a.deadline > time.Now().UnixMilli() && a.deadline <= time.Now().UnixMilli()+terms.MaxLifetime, "expiry must be within 30 days")
}
func hash(a *agreement) string {
	return terms.Digest([]string{"bagley/v1", runtime.ChainID(), protocolPath, a.id, terms.Number(a.version), a.title, a.description, string(a.sponsor), string(a.contributor), string(a.projectOwner), string(a.curator), a.project, a.role, terms.Number(a.amount), terms.Number(a.deadline), terms.Number(a.projectVersion), terms.Number(a.curatorEpoch)})
}
func Create(cur realm, title, description string, contributor, projectOwner, curator address, project, role string, amount, deadline int64) string {
	caller := direct(cur)
	count++
	id := terms.Number(count)
	a := &agreement{id: id, title: title, description: description, sponsor: caller, contributor: contributor, projectOwner: projectOwner, curator: curator, project: project, role: role, amount: amount, deadline: deadline, version: 1, createdAt: time.Now().UnixMilli(), approvals: make(map[address]bool), projectVersion: roles.Version(project), curatorEpoch: publications.Epoch(curator)}
	validate(a)
	a.digest = hash(a)
	agreements[id] = a
	return id
}
func Revise(cur realm, id, title, description, role string, amount, deadline int64) {
	caller := direct(cur)
	a := get(id)
	live(a)
	terms.Require(caller == a.sponsor, "only the sponsor")
	terms.Require(!escrow.IsFunded(a.digest, a.sponsor), "cancel and refund funded terms before replacing them")
	a.title = title
	a.description = description
	a.role = role
	a.amount = amount
	a.deadline = deadline
	a.version++
	a.projectVersion = roles.Version(a.project)
	a.curatorEpoch = publications.Epoch(a.curator)
	validate(a)
	a.approvals = make(map[address]bool)
	a.digest = hash(a)
}
func Approve(cur realm, id, digest string) {
	caller := direct(cur)
	a := get(id)
	live(a)
	terms.Require(digest == a.digest, "terms changed; review the current version")
	terms.Require(caller == a.sponsor || caller == a.projectOwner || caller == a.curator, "not a named approver")
	terms.Require(!a.approvals[caller], "already approved")
	a.approvals[caller] = true
}
func Revoke(cur realm, id string) {
	caller := direct(cur)
	a := get(id)
	live(a)
	terms.Require(a.approvals[caller], "no approval to revoke")
	a.approvals[caller] = false
}
func Cancel(cur realm, id string) {
	caller := direct(cur)
	a := get(id)
	live(a)
	terms.Require(caller == a.sponsor, "only the sponsor")
	a.cancelled = true
	escrow.Unlock(cross(cur), a.digest, a.sponsor)
}
func funded(a *agreement) bool {
	return escrow.CanRelease(a.digest, a.sponsor, a.contributor, a.amount, a.deadline, protocolPath)
}
func localRole(a *agreement) bool {
	return roles.CanGrant(a.digest, a.project, a.projectOwner, a.contributor, a.role, a.deadline, a.projectVersion, protocolPath)
}
func localPublication(a *agreement) bool {
	return publications.CanPublish(a.digest, a.project, a.title, a.curator, a.deadline, a.curatorEpoch)
}
func ready(a *agreement) bool {
	return !a.executed && !a.cancelled && time.Now().UnixMilli() < a.deadline && a.approvals[a.sponsor] && a.approvals[a.projectOwner] && a.approvals[a.curator] && funded(a) && localRole(a) && localPublication(a)
}

// No recovery or external callbacks: a cross-realm abort fails the entire tx.
func Execute(cur realm, id, digest string) {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	a := get(id)
	live(a)
	terms.Require(digest == a.digest, "terms changed")
	terms.Require(ready(a), "approvals, deposit, or application state are not ready")
	a.executed = true
	escrow.Release(cross(cur), a.digest, a.sponsor, a.contributor, a.amount, a.deadline)
	roles.Grant(cross(cur), a.digest, a.project, a.projectOwner, a.contributor, a.role, a.deadline, a.projectVersion)
	publications.Publish(cross(cur), a.digest, a.project, a.title, a.curator, a.deadline, a.curatorEpoch)
	terms.Require(roles.RoleOf(a.project, a.contributor) == a.role && publications.Exists(a.digest), "postcondition failed")
	a.receiptHeight = runtime.ChainHeight()
}
func Count() int64             { return count }
func GetJSON(id string) string { return json(get(id)) }
func ListJSON(offset, limit int64) string {
	terms.Require(offset >= 0 && limit > 0 && limit <= 20, "page size must be 1..20")
	out := "["
	added := false
	for i := count - offset; i > 0 && i > count-offset-limit; i-- {
		if added {
			out += ","
		}
		out += json(agreements[terms.Number(i)])
		added = true
	}
	return out + "]"
}
func json(a *agreement) string {
	q := terms.Quote
	n := terms.Number
	b := terms.Bool
	approvals := "["
	comma := ""
	for _, p := range []address{a.sponsor, a.projectOwner, a.curator} {
		if a.approvals[p] {
			approvals += comma + q(string(p))
			comma = ","
		}
	}
	approvals += "]"
	return "{\"id\":" + q(a.id) + ",\"title\":" + q(a.title) + ",\"description\":" + q(a.description) + ",\"sponsor\":" + q(string(a.sponsor)) + ",\"contributor\":" + q(string(a.contributor)) + ",\"projectOwner\":" + q(string(a.projectOwner)) + ",\"curator\":" + q(string(a.curator)) + ",\"project\":" + q(a.project) + ",\"role\":" + q(a.role) + ",\"amount\":" + q(n(a.amount)) + ",\"deadline\":" + n(a.deadline) + ",\"version\":" + n(a.version) + ",\"digest\":" + q(a.digest) + ",\"createdAt\":" + n(a.createdAt) + ",\"approvals\":" + approvals + ",\"funded\":" + b(escrow.IsFunded(a.digest, a.sponsor)) + ",\"executed\":" + b(a.executed) + ",\"cancelled\":" + b(a.cancelled) + ",\"withdrawn\":" + b(escrow.IsWithdrawn(a.digest, a.sponsor)) + ",\"receiptHeight\":" + n(a.receiptHeight) + ",\"projectVersion\":" + n(a.projectVersion) + ",\"curatorEpoch\":" + n(a.curatorEpoch) + ",\"roleAuthorized\":" + b(localRole(a)) + ",\"publicationAuthorized\":" + b(localPublication(a)) + ",\"ready\":" + b(ready(a)) + "}"
}
func Render(path string) string {
	out := "# Bagley\n\n## Commit together.\n\nVersioned agreements for independent people and applications. Funding, project permissions, and publication execute together or the transaction aborts. Testnet only.\n\n"
	if path == "" {
		out += "| Agreement | State |\n|---|---|\n"
		for i := count; i > 0 && i > count-20; i-- {
			a := agreements[terms.Number(i)]
			state := "Collecting approvals"
			if a.executed {
				state = "Executed"
			} else if a.cancelled {
				state = "Cancelled"
			} else if time.Now().UnixMilli() >= a.deadline {
				state = "Expired"
			} else if ready(a) {
				state = "Ready"
			}
			out += "| [Agreement " + a.id + "](:" + a.id + ") | " + state + " |\n"
		}
		return out
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || agreements[terms.Number(id)] == nil {
		return out + "Agreement not found."
	}
	a := agreements[terms.Number(id)]
	// User prose is represented as JSON in code fencing; escape backticks too.
	safe := strings.ReplaceAll(GetJSON(a.id), "`", "\\u0060")
	return out + "## Agreement " + a.id + "\n\n```json\n" + safe + "\n```\n\n[All agreements](:)"
}
