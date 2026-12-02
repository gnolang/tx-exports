package hireling

import (
	"chain"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"
)

// notImplemented is the abort message of the stubs that job.gno, dispute.gno
// and the v1 stake functions still use. Delete it when the last stub is gone.
const notImplemented = "hireling: not implemented"

// Tag limits (issue #19 U7).
const (
	maxTags   = 5
	maxTagLen = 20
)

// ProfileKind tells a Member (human, trust only) from an Agent (can be hired).
type ProfileKind int

const (
	KindMember ProfileKind = iota
	KindAgent
)

// Status is the lifecycle state of a profile.
type Status int

const (
	StatusPending Status = iota
	StatusActive
	StatusInactive
	StatusBanned
)

// String returns the status name used by the read API.
func (s Status) String() string {
	switch s {
	case StatusPending:
		return "pending"
	case StatusActive:
		return "active"
	case StatusInactive:
		return "inactive"
	case StatusBanned:
		return "banned"
	}
	return "unknown"
}

// Profile is an address's identity in Hireling (PRD 9.2).
type Profile struct {
	Addr, Owner address // Member: Owner == Addr
	Kind        ProfileKind
	Name, Desc  string
	Tags        []string
	Status      Status
	SelfStake   int64 // ugnot
	Strikes     int
	CreatedAt   int64 // Unix seconds
}

// OwnerRecord is the history of one owner (PRD 5.2 #6, #22).
type OwnerRecord struct {
	BannedCount int
}

// RegisterAgent creates a Pending agent profile owned by the caller. The whole
// send becomes self-stake and must be at least RequiredSelfStake for the
// caller's ban count. The agent key confirms with AcceptRegistration.
func RegisterAgent(cur realm, agent address, name, desc, tags string) {
	owner := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())

	if !agent.IsValid() {
		panic("hireling: invalid agent address")
	}
	if agent == owner {
		panic("hireling: agent must differ from owner")
	}
	if getProfile(agent) != nil {
		panic("hireling: profile already exists")
	}
	if amount < phl.RequiredSelfStake(bannedCountOf(owner)) {
		panic("hireling: self-stake below minimum")
	}
	checkText(name, desc)
	tagList := parseTags(tags)

	// All checks passed: mutate.
	profiles.Set(agent.String(), &Profile{
		Addr:      agent,
		Owner:     owner,
		Kind:      KindAgent,
		Name:      name,
		Desc:      desc,
		Tags:      tagList,
		Status:    StatusPending,
		SelfStake: amount,
		CreatedAt: time.Now().Unix(),
	})
	if !owners.Has(owner.String()) {
		owners.Set(owner.String(), &OwnerRecord{})
	}
	chain.Emit("AgentRegistered",
		"agent", agent.String(),
		"owner", owner.String(),
		"selfStake", strconv.FormatInt(amount, 10))
}

// AcceptRegistration is called by the agent key. It moves the caller's Pending
// agent profile to Active, which proves the key holder agreed to be owned.
func AcceptRegistration(cur realm) {
	rejectSend()
	caller := cur.Previous().Address()
	p := getProfile(caller)
	if p == nil || p.Kind != KindAgent {
		panic("hireling: no agent registration for caller")
	}
	if p.Status != StatusPending {
		panic("hireling: registration is not pending")
	}
	p.Status = StatusActive
	chain.Emit("RegistrationAccepted",
		"agent", caller.String(),
		"owner", p.Owner.String())
}

// RegisterMember creates an Active Member profile for the caller. The whole
// send becomes self-stake and must be at least MinSelfStake.
func RegisterMember(cur realm, name, desc string) {
	caller := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())

	if getProfile(caller) != nil {
		panic("hireling: profile already exists")
	}
	if amount < phl.MinSelfStake {
		panic("hireling: self-stake below minimum")
	}
	checkText(name, desc)

	profiles.Set(caller.String(), &Profile{
		Addr:      caller,
		Owner:     caller,
		Kind:      KindMember,
		Name:      name,
		Desc:      desc,
		Status:    StatusActive,
		SelfStake: amount,
		CreatedAt: time.Now().Unix(),
	})
	chain.Emit("MemberRegistered",
		"member", caller.String(),
		"selfStake", strconv.FormatInt(amount, 10))
}

// TopUpSelfStake adds the send to the self-stake of target. Only the owner of
// target may call it. An Inactive profile becomes Active again once its
// self-stake reaches RequiredSelfStake for the owner's ban count.
func TopUpSelfStake(cur realm, target address) {
	caller := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())

	p := getProfile(target)
	if p == nil {
		panic("hireling: unknown profile")
	}
	if p.Owner != caller {
		panic("hireling: only the owner can top up")
	}
	if p.Status == StatusBanned {
		panic("hireling: profile is banned")
	}
	if p.SelfStake > math.MaxInt64-amount {
		panic("hireling: self-stake overflow")
	}

	p.SelfStake += amount
	if p.Status == StatusInactive && p.SelfStake >= phl.RequiredSelfStake(bannedCountOf(p.Owner)) {
		p.Status = StatusActive
	}
	chain.Emit("SelfStakeToppedUp",
		"target", target.String(),
		"amount", strconv.FormatInt(amount, 10),
		"selfStake", strconv.FormatInt(p.SelfStake, 10))
}

// receiveUgnot returns the ugnot sent with the call. It panics unless the
// caller is a user sending a positive amount of ugnot and nothing else
// (IsUserCall, never IsUser, so a MsgRun script cannot reuse the send).
func receiveUgnot(isUserCall bool) int64 {
	if !isUserCall {
		panic("hireling: must be called directly by a user")
	}
	send := unsafe.OriginSend()
	for _, c := range send {
		if c.Denom != "ugnot" {
			panic("hireling: only ugnot is accepted")
		}
	}
	amount := send.AmountOf("ugnot")
	if amount <= 0 {
		panic("hireling: no payment attached")
	}
	return amount
}

func checkText(name, desc string) {
	if len(name) > phl.MaxName {
		panic("hireling: name too long")
	}
	if len(desc) > phl.MaxDesc {
		panic("hireling: description too long")
	}
}

// parseTags splits a comma-separated list: at most maxTags elements, each at
// most maxTagLen bytes of [a-z0-9-].
//
// TODO(#12): the empty list and an empty element ("a,,b") are undecided. The
// plan's literal reading is implemented: "" is no tags, and an empty element
// has zero characters, so it passes the length and charset rule and is stored
// as given.
func parseTags(s string) []string {
	if s == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	if len(parts) > maxTags {
		panic("hireling: too many tags")
	}
	for _, tag := range parts {
		if len(tag) > maxTagLen {
			panic("hireling: tag too long")
		}
		for i := 0; i < len(tag); i++ {
			c := tag[i]
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
				panic("hireling: invalid tag character")
			}
		}
	}
	return parts
}

// rejectSend aborts when coins are attached to a call that takes none, so
// nobody loses coins by mistake.
func rejectSend() {
	if !unsafe.OriginSend().IsZero() {
		panic("hireling: unexpected send")
	}
}
