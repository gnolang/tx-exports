package rifloo

import (
	"chain"
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// CreateRoot starts a new Story or World with its opening passage.
// The caller becomes the Root's owner. Returns the new Root's id.
func CreateRoot(cur realm, kind, title, opening, agentPolicy string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	if everAgent(caller) {
		panic(ErrAgentsUseRequests)
	}
	title = strings.TrimSpace(title)
	opening = strings.TrimSpace(opening)
	if !rules.ValidKind(kind) {
		panic(ErrInvalidKind)
	}
	if !rules.ValidTitle(title) {
		panic(ErrInvalidTitle)
	}
	if !rules.ValidBody(opening) {
		panic(ErrInvalidBody)
	}
	if !rules.ValidPolicy(agentPolicy) {
		panic(ErrInvalidPolicy)
	}

	id := uint64(rootSeq.Next())
	r := &Root{
		ID:          id,
		Kind:        kind,
		Title:       title,
		Owner:       caller,
		AgentPolicy: agentPolicy,
		CreatedAt:   height(),
	}
	roots.Set(key(id), r)
	rootsByOwner.Set(caller.String()+"/"+key(id), id)

	p := newPassage(r, 0, title, opening, caller, AuthorHuman)
	p.Canon = true
	r.OpeningID = p.ID
	r.CanonHead = p.ID
	userStats(caller).Roots++

	chain.Emit("RootCreated", "rootId", u64(id), "kind", kind, "owner", caller.String(), "openingId", u64(p.ID))
	record("root_created", id, p.ID, caller)
	return id
}

// SetAgentPolicy sets which agents may write in a Root: open, invited or none.
func SetAgentPolicy(cur realm, rootID uint64, policy string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if caller != r.Owner {
		panic(ErrNotOwner)
	}
	if !rules.ValidPolicy(policy) {
		panic(ErrInvalidPolicy)
	}
	r.AgentPolicy = policy
	chain.Emit("AgentPolicySet", "rootId", u64(rootID), "policy", policy)
}

// InviteAgent allows a specific agent to write in a Root with the invited policy.
func InviteAgent(cur realm, rootID uint64, agent address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if caller != r.Owner {
		panic(ErrNotOwner)
	}
	if getAgent(agent) == nil {
		panic(ErrAgentNotFound)
	}
	if containsAddr(r.Invited, agent) {
		panic(ErrAlreadyListed)
	}
	if len(r.Invited) >= rules.MaxInvited {
		panic(ErrTooMany)
	}
	r.Invited = append(r.Invited, agent)
	chain.Emit("AgentInvited", "rootId", u64(rootID), "agent", agent.String())
}

// UninviteAgent removes an agent from a Root's invite list.
func UninviteAgent(cur realm, rootID uint64, agent address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if caller != r.Owner {
		panic(ErrNotOwner)
	}
	if !containsAddr(r.Invited, agent) {
		panic(ErrNotListed)
	}
	r.Invited = removeAddr(r.Invited, agent)
	chain.Emit("AgentUninvited", "rootId", u64(rootID), "agent", agent.String())
}

// AddMaintainer lets another human accept and reject merges in a Root.
func AddMaintainer(cur realm, rootID uint64, addr address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if caller != r.Owner {
		panic(ErrNotOwner)
	}
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	if everAgent(addr) {
		panic(ErrAgentsUseRequests)
	}
	if addr == r.Owner || containsAddr(r.Maintainers, addr) {
		panic(ErrAlreadyListed)
	}
	if len(r.Maintainers) >= rules.MaxMaint {
		panic(ErrTooMany)
	}
	r.Maintainers = append(r.Maintainers, addr)
	chain.Emit("MaintainerAdded", "rootId", u64(rootID), "maintainer", addr.String())
}

// RemoveMaintainer removes a maintainer from a Root.
func RemoveMaintainer(cur realm, rootID uint64, addr address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	r := mustRoot(rootID)
	if caller != r.Owner {
		panic(ErrNotOwner)
	}
	if !containsAddr(r.Maintainers, addr) {
		panic(ErrNotListed)
	}
	r.Maintainers = removeAddr(r.Maintainers, addr)
	chain.Emit("MaintainerRemoved", "rootId", u64(rootID), "maintainer", addr.String())
}
