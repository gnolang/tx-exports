package hireling

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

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

// Status is the lifecycle state of a profile. A registration claim is not a
// profile, so there is no pending status.
type Status int

const (
	StatusActive Status = iota + 1
	StatusInactive
	StatusBanned
)

// String returns the status name used by the read API.
func (s Status) String() string {
	switch s {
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
//
// Field upkeep: registry.gno and stake.gno own Self.Stake, Status (except the
// ban) and the unbond rules. job.gno owns AcceptSeq, OpenJobs, WaitingJobs and
// Self.Locked (through Self.Lock, Unlock and SlashLocked); a disputed job stays
// in OpenJobs until Resolve, which is what holds back the vouchers' payout.
// dispute.gno owns Strikes and the ban.
type Profile struct {
	Addr, Owner address // Member: Owner == Addr
	Kind        ProfileKind
	Name, Desc  string
	Tags        []string
	Status      Status
	Self        phl.Self // Stake and Locked in ugnot
	// AcceptSeq is the sequence number of the latest accepted job. It starts
	// at 0, and the first accepted job gets 1, so a watermark of 0 never blocks
	// an exit (CanExit).
	AcceptSeq uint64
	// OpenJobs holds the accepted jobs that are not closed, keyed by
	// seqKey(AcceptSeq) so that the first key is the oldest. Only the keys are
	// read here; the value is job.gno's.
	OpenJobs avl.Tree
	// WaitingJobs counts the jobs not accepted yet, at most MaxWaitingJobs. It
	// starts at 0; job.gno maintains it.
	WaitingJobs int
	Strikes     int
	CreatedAt   int64 // Unix seconds
}

// Claim is an owner's pending registration of an agent address (PRD F1). It
// holds the owner's self-stake until the agent accepts or the owner cancels.
type Claim struct {
	Agent, Owner address
	Name, Desc   string
	Tags         []string
	Stake        int64 // ugnot
	CreatedAt    int64 // Unix seconds; for the read API
}

// OwnerRecord is the history of one owner (PRD 5.2 #6, #22).
type OwnerRecord struct {
	BannedCount int
}

func claimKey(agent, owner address) string {
	return agent.String() + "/" + owner.String()
}

func getClaim(agent, owner address) *Claim {
	v := claims.Get(claimKey(agent, owner))
	if v == nil {
		return nil
	}
	return v.(*Claim)
}

// requiredStakeOf is the self-stake p needs to stay Active: RequiredSelfStake
// for the owner's ban count for an agent, MinSelfStake for a member.
func requiredStakeOf(p *Profile) int64 {
	if p.Kind == KindAgent {
		return phl.RequiredSelfStake(bannedCountOf(p.Owner))
	}
	return phl.MinSelfStake
}

// refreshStatus sets an Active profile to Inactive when its self-stake is below
// what it requires. It never changes Banned, and it never reactivates:
// TopUpSelfStake does that. Call it after any change of Self.Stake that is not
// a top-up (owner unbond, owner slash).
func refreshStatus(p *Profile) {
	if p.Status == StatusActive && p.Self.Stake < requiredStakeOf(p) {
		p.Status = StatusInactive
	}
}

// RegisterAgent creates a claim on agent, keyed by agent and owner (PRD F1).
// The whole send is held as the claim's self-stake and must be at least
// RequiredSelfStake for the caller's ban count. A claim is not a profile: it
// has no score and blocks nobody else. The agent key turns it into an Active
// profile with AcceptRegistration; the owner takes the stake back with
// CancelRegistration.
func RegisterAgent(cur realm, agent address, name, desc, tags string) {
	owner := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())
	rejectCouncil(owner, agent)

	if !agent.IsValid() {
		panic("hireling: invalid agent address")
	}
	if agent == owner {
		panic("hireling: agent must differ from owner")
	}
	if getProfile(agent) != nil {
		panic("hireling: profile exists")
	}
	if getClaim(agent, owner) != nil {
		panic("hireling: claim exists")
	}
	if amount < phl.RequiredSelfStake(bannedCountOf(owner)) {
		panic("hireling: self-stake below minimum")
	}
	checkText(name, desc)
	tagList := parseTags(tags)

	// All checks passed: mutate.
	claims.Set(claimKey(agent, owner), &Claim{
		Agent:     agent,
		Owner:     owner,
		Name:      name,
		Desc:      desc,
		Tags:      tagList,
		Stake:     amount,
		CreatedAt: time.Now().Unix(),
	})
	chain.Emit("AgentRegistered",
		"agent", agent.String(),
		"owner", owner.String(),
		"selfStake", strconv.FormatInt(amount, 10))
}

// AcceptRegistration is called by the agent key. The agent names the owner
// whose claim it accepts (the owner argument only selects the claim; the
// caller is always the agent). It creates an Active profile from that claim and
// consumes it; claims of other owners stay and can be cancelled. The required
// self-stake is checked again against the owner's current ban count.
func AcceptRegistration(cur realm, owner address) {
	rejectSend()
	agent := cur.Previous().Address()
	rejectCouncil(agent, owner)

	c := getClaim(agent, owner)
	if c == nil {
		panic("hireling: no registration claim")
	}
	if getProfile(agent) != nil {
		panic("hireling: profile exists")
	}
	if c.Stake < phl.RequiredSelfStake(bannedCountOf(owner)) {
		panic("hireling: self-stake below minimum")
	}

	claims.Remove(claimKey(agent, owner))
	agentCount++
	profiles.Set(agent.String(), &Profile{
		Addr:      agent,
		Owner:     owner,
		Kind:      KindAgent,
		Name:      c.Name,
		Desc:      c.Desc,
		Tags:      c.Tags,
		Status:    StatusActive,
		Self:      phl.Self{Stake: c.Stake},
		CreatedAt: time.Now().Unix(),
	})
	if !owners.Has(owner.String()) {
		owners.Set(owner.String(), &OwnerRecord{})
	}
	chain.Emit("RegistrationAccepted",
		"agent", agent.String(),
		"owner", owner.String())
}

// CancelRegistration withdraws the caller's claim on agent. The full stake goes
// to the caller's claimable balance (paid by Withdraw). It works while the
// claim waits, also after the agent accepted another owner.
func CancelRegistration(cur realm, agent address) {
	rejectSend()
	owner := cur.Previous().Address()

	c := getClaim(agent, owner)
	if c == nil {
		panic("hireling: no registration claim")
	}
	stake := c.Stake
	claims.Remove(claimKey(agent, owner))
	creditBalance(owner, stake)
	chain.Emit("RegistrationCancelled",
		"agent", agent.String(),
		"owner", owner.String(),
		"refund", strconv.FormatInt(stake, 10))
}

// RegisterMember creates an Active Member profile for the caller. The whole
// send becomes self-stake and must be at least MinSelfStake.
func RegisterMember(cur realm, name, desc string) {
	caller := cur.Previous().Address()
	amount := receiveUgnot(cur.Previous().IsUserCall())
	rejectCouncil(caller)

	if getProfile(caller) != nil {
		panic("hireling: profile exists")
	}
	if amount < phl.MinSelfStake {
		panic("hireling: self-stake below minimum")
	}
	checkText(name, desc)

	memberCount++
	profiles.Set(caller.String(), &Profile{
		Addr:      caller,
		Owner:     caller,
		Kind:      KindMember,
		Name:      name,
		Desc:      desc,
		Status:    StatusActive,
		Self:      phl.Self{Stake: amount},
		CreatedAt: time.Now().Unix(),
	})
	chain.Emit("MemberRegistered",
		"member", caller.String(),
		"selfStake", strconv.FormatInt(amount, 10))
}

// TopUpSelfStake adds the send to the self-stake of target. Only the owner of
// target may call it. An Inactive profile becomes Active again once its
// self-stake reaches what it requires. A claim is not a profile, so it cannot
// be topped up.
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

	p.Self.TopUp(amount) // checks overflow before it changes anything
	if p.Status == StatusInactive && p.Self.Stake >= requiredStakeOf(p) {
		p.Status = StatusActive
	}
	chain.Emit("SelfStakeToppedUp",
		"target", target.String(),
		"amount", strconv.FormatInt(amount, 10),
		"selfStake", strconv.FormatInt(p.Self.Stake, 10))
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
// most maxTagLen bytes of [a-z0-9-]. "" means no tags. An empty element ("a,,b",
// ",a", "a,") aborts (decided for #12).
func parseTags(s string) []string {
	if s == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	if len(parts) > maxTags {
		panic("hireling: too many tags")
	}
	for _, tag := range parts {
		if tag == "" {
			panic("hireling: empty tag")
		}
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
