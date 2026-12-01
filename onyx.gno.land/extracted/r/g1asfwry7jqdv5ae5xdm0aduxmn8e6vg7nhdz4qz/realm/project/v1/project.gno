package project

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/access/v1"
)

type record struct {
	id      string
	name    string
	owner   address
	created int64
	grants  map[address]access.Grant
}

var projects = make(map[string]*record)
var ids []string

func signer(cur realm) address {
	if !cur.Previous().IsUserCall() || len(unsafe.OriginSend()) != 0 {
		panic("expected a direct wallet call without funds")
	}
	return cur.Previous().Address()
}

func require(id string) *record {
	p := projects[id]
	if p == nil {
		panic("project does not exist")
	}
	return p
}

func Register(cur realm, id string, name string) {
	owner := signer(cur)
	if !access.ID(id) || !access.Text(name, 80) || strings.TrimSpace(name) == "" {
		panic("invalid project id or name")
	}
	if projects[id] != nil {
		panic("project id is already registered")
	}
	projects[id] = &record{id: id, name: name, owner: owner, created: time.Now().Unix(), grants: make(map[address]access.Grant)}
	ids = append(ids, id)
	chain.Emit("ProjectRegistered", "project", id, "owner", string(owner))
}

func Grant(cur realm, id string, account address, role string, expires int64) {
	actor := signer(cur)
	p := require(id)
	if actor != p.owner {
		panic("only the project owner can grant roles")
	}
	if !account.IsValid() || account == actor || !access.ValidRole(role) || (expires != 0 && expires <= time.Now().Unix()) {
		panic("invalid role, account, or expiry")
	}
	p.grants[account] = access.Grant{Role: role, Expires: expires}
	chain.Emit("ProjectRoleGranted", "project", id, "account", string(account), "role", role)
}

func Revoke(cur realm, id string, account address) {
	actor := signer(cur)
	p := require(id)
	if actor != p.owner {
		panic("only the project owner can revoke roles")
	}
	delete(p.grants, account)
	chain.Emit("ProjectRoleRevoked", "project", id, "account", string(account))
}

// HasRole reads authorization for an explicitly provided address.
func HasRole(id string, account address, role string) bool {
	p := projects[id]
	return p != nil && access.ValidRole(role) &&
		(p.owner == account || p.grants[account].Allows(role, time.Now().Unix()))
}

func Access(id string, account address) string {
	p := require(id)
	if p.owner == account {
		return "owner"
	}
	if HasRole(id, account, access.Maintainer) {
		return access.Maintainer
	}
	if HasRole(id, account, access.Reviewer) {
		return access.Reviewer
	}
	return ""
}

func AccessJSON(id string, account address) string {
	return strconv.Quote(Access(id, account))
}

func encode(p *record) string {
	return `{"id":` + strconv.Quote(p.id) + `,"name":` + strconv.Quote(p.name) +
		`,"owner":` + strconv.Quote(string(p.owner)) + `,"created":` + strconv.FormatInt(p.created, 10) + "}"
}

func Read(id string) string {
	if p := projects[id]; p != nil {
		return encode(p)
	}
	return "null"
}

func List(offset int) string {
	if offset < 0 {
		panic("invalid offset")
	}
	entries := make([]string, 0, 20)
	for i := len(ids)-1-offset; i >= 0 && len(entries) < 20; i-- {
		entries = append(entries, encode(projects[ids[i]]))
	}
	return "[" + strings.Join(entries, ",") + "]"
}

func Render(id string) string {
	if id == "" {
		return "# Realm Projects\n\nUse the Realm console to browse projects and their maintainers."
	}
	p := require(id)
	return "# Realm Project\n\nProject: " + p.id + "\n\nOwner: " + string(p.owner)
}
