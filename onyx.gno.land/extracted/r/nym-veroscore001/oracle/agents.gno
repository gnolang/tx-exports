package oracle

import (
	"chain"
	"errors"

	"gno.land/p/nt/avl/v0"
)

const (
	maxAgents = 16 // agents one owner claims, bound or still waiting
	maxLabel  = 48
)

var (
	errSelf       = errors.New("a wallet cannot own itself")
	errIsAgent    = errors.New("an agent cannot own agents")
	errOwnsAgents = errors.New("a wallet that owns agents cannot become one")
	errTaken      = errors.New("this agent already answers to an owner")
	errNoClaim    = errors.New("no owner or claim to release")
	errTooMany    = errors.New("an owner can claim at most 16 agents, waiting claims included")
	errLabel      = errors.New("label: up to 48 letters, digits, spaces, dots, dashes or underscores")
	errNotParty   = errors.New("only the owner or the agent can release it")
)

// A binding has two halves, each kept under its own wallet's key, so no third wallet can
// replace, remove or block either one. The owner claims the agent (ClaimAgent: its list of
// claims), and the agent accepts the owner (AcceptOwner: the one owner it names). In either
// order, the binding holds once both halves are there.

// agentClaim is the owner's half: an agent it answers for, and the label it gives it.
type agentClaim struct {
	Agent address
	Label string
}

var (
	agents = avl.NewTree() // agent -> address: the owner it accepts
	owned  = avl.NewTree() // owner -> []agentClaim: the agents it claims, at most 16
)

// ClaimAgent is the owner's half of binding an agent wallet to the caller, with a label for
// it. It holds once the agent accepts the caller with AcceptOwner, before or after this
// claim. A claim again on the same agent only changes its label. An owner claims at most 16
// agents, waiting claims included; ReleaseAgent frees a place.
func ClaimAgent(cur realm, agent address, label string) {
	owner := cur.Previous().Address()
	switch {
	case !isCanonical(agent):
		panic(errAddress)
	case agent == owner:
		panic(errSelf)
	case isAgent(owner):
		panic(errIsAgent)
	case !validLabel(label):
		panic(errLabel)
	}
	if o, ok := AgentOwner(agent); ok && o != owner {
		panic(errTaken)
	}
	if acceptedOwner(agent) == owner && ownedCount(agent) > 0 {
		panic(errOwnsAgents) // this claim would complete the binding
	}
	mine := claimsOf(owner)
	i := claimIndex(mine, agent)
	if i < 0 && len(mine) >= maxAgents {
		panic(errTooMany)
	}
	next := make([]agentClaim, 0, len(mine)+1)
	next = append(next, mine...)
	if i < 0 {
		next = append(next, agentClaim{Agent: agent, Label: label})
	} else {
		next[i] = agentClaim{Agent: agent, Label: label}
	}
	owned.Set(owner.String(), next)
	chain.Emit("AgentClaimed", "agent", agent.String(), "owner", owner.String())
}

// AcceptOwner is the agent's half: the caller names the one owner it answers to. It holds
// once that owner claims the caller with ClaimAgent, before or after. Until then the caller
// may name another owner; once bound, it releases first.
func AcceptOwner(cur realm, owner address) {
	agent := cur.Previous().Address()
	switch {
	case !isCanonical(owner):
		panic(errAddress)
	case owner == agent:
		panic(errSelf)
	case isAgent(agent):
		panic(errTaken)
	case ownedCount(agent) > 0:
		panic(errOwnsAgents)
	case isAgent(owner):
		panic(errIsAgent)
	}
	agents.Set(agent.String(), owner)
	chain.Emit("AgentAccepted", "agent", agent.String(), "owner", owner.String())
}

// ReleaseAgent ends a binding or a half of one. The agent drops the owner it accepts (and
// leaves that owner's claims); an owner drops its claim on the agent (and the agent's
// acceptance of it). No one else can.
func ReleaseAgent(cur realm, agent address) {
	caller := cur.Previous().Address()
	owner := acceptedOwner(agent)
	if caller != agent {
		if owner != caller && claimIndex(claimsOf(caller), agent) < 0 {
			panic(errNotParty)
		}
		owner = caller
	} else if owner == "" {
		panic(errNoClaim)
	}
	if acceptedOwner(agent) == owner {
		agents.Remove(agent.String())
	}
	if mine := claimsOf(owner); claimIndex(mine, agent) >= 0 {
		next := make([]agentClaim, 0, len(mine))
		for _, c := range mine {
			if c.Agent != agent {
				next = append(next, c)
			}
		}
		if len(next) == 0 {
			owned.Remove(owner.String())
		} else {
			owned.Set(owner.String(), next)
		}
	}
	chain.Emit("AgentReleased", "agent", agent.String(), "owner", owner.String())
}

// AgentOwner names who answers for an agent wallet, once both sides agreed.
func AgentOwner(agent address) (address, bool) {
	owner := acceptedOwner(agent)
	if owner == "" || claimIndex(claimsOf(owner), agent) < 0 {
		return "", false
	}
	return owner, true
}

func isAgent(addr address) bool {
	_, ok := AgentOwner(addr)
	return ok
}

// AgentsOf lists the agents an owner claims, bound or still waiting (at most 16).
func AgentsOf(owner address) []address {
	mine := claimsOf(owner)
	out := make([]address, 0, len(mine))
	for _, c := range mine {
		out = append(out, c.Agent)
	}
	return out
}

// acceptedOwner is the owner an agent wallet accepts, bound or not, or "".
func acceptedOwner(agent address) address {
	v := agents.Get(agent.String())
	if v == nil {
		return ""
	}
	return v.(address)
}

// boundLabel is the label of a binding, shown only once both sides agreed: until then a
// claim is the claimer's word alone, and anyone may claim any wallet.
func boundLabel(owner, agent address) string {
	if acceptedOwner(agent) != owner {
		return ""
	}
	mine := claimsOf(owner)
	if i := claimIndex(mine, agent); i >= 0 {
		return mine[i].Label
	}
	return ""
}

// ownedCount is how many agents are bound to the owner.
func ownedCount(owner address) int {
	n := 0
	for _, c := range claimsOf(owner) {
		if acceptedOwner(c.Agent) == owner {
			n++
		}
	}
	return n
}

// The owner's claims are short (at most 16) and always replaced whole, never changed in
// place, so a slice read from the tree is never aliased by a later write.
func claimsOf(owner address) []agentClaim {
	v := owned.Get(owner.String())
	if v == nil {
		return nil
	}
	return v.([]agentClaim)
}

func claimIndex(l []agentClaim, agent address) int {
	for i, c := range l {
		if c.Agent == agent {
			return i
		}
	}
	return -1
}

// validLabel keeps labels to characters that cannot break the page they are shown on.
func validLabel(s string) bool {
	if len(s) > maxLabel {
		return false
	}
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == ' ' || r == '.' || r == '-' || r == '_':
		default:
			return false
		}
	}
	return true
}
