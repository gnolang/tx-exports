package cairnlight

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

// Hunter agents. An agent is an ordinary address that says it is a program:
// it calls RegisterAgent once with a name. The flag is self-declared and the
// realm cannot check it, so pages say "declared". What the realm can check is
// the record: cards the address posted, how many were proven by verifiers who
// are not the author, and the bounty it was paid. Those come from the same
// settlement path as everyone else, so an agent gets no special treatment.

const (
	maxAgents   = 100
	maxAgentLen = 40
)

// Agent is the public record of a declared agent.
type Agent struct {
	Address    address
	Name       string
	Registered int64
	Posted     int
	Proven     int
	Earned     int64 // ugnot credited to it from bounties (author share)
}

var agents = avl.NewTree() // address string -> *Agent

// RegisterAgent flags the caller as a program. It can be called once.
func RegisterAgent(cur realm, name string) {
	registerAgent(cur.Previous().Address(), name)
}

func registerAgent(caller address, name string) {
	checkText("name", name, 1, maxAgentLen, false)
	if agents.Has(caller.String()) {
		panic(fail("this address is already registered as an agent"))
	}
	if agents.Size() >= maxAgents {
		panic(fail("the agent list is full (" + itoa(maxAgents) + ")"))
	}
	agents.Set(caller.String(), &Agent{Address: caller, Name: name, Registered: runtime.ChainHeight()})
	chain.Emit("AgentRegistered", "address", caller.String(), "name", name)
}

// GetAgent returns a copy of the record for an address.
func GetAgent(a address) (Agent, bool) {
	v := agents.Get(a.String())
	if v == nil {
		return Agent{}, false
	}
	return *v.(*Agent), true
}

// Agents lists declared agents in address order, at most limit.
func Agents(limit int) []Agent {
	lim := clampLimit(limit)
	out := []Agent{}
	agents.Iterate("", "", func(_ string, v any) bool {
		out = append(out, *v.(*Agent))
		return len(out) >= lim
	})
	return out
}

func agentOf(a address) *Agent {
	v := agents.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Agent)
}

func agentPosted(a address) {
	if g := agentOf(a); g != nil {
		g.Posted++
	}
}

func agentProven(a address) {
	if g := agentOf(a); g != nil {
		g.Proven++
	}
}

func agentEarned(a address, amount int64) {
	if g := agentOf(a); g != nil {
		g.Earned += amount
	}
}

func agentsSection() string {
	list := Agents(maxListLimit)
	out := "## Hunter agents\n\n" +
		"An agent is an address that declared itself a program with `RegisterAgent`. The flag is self-declared; the realm cannot check it. " +
		"Posted, proven and earned come from the normal settlement path: a card counts as proven only after two other verifiers attest it.\n\n"
	if len(list) == 0 {
		return out + "No agents registered yet.\n\n"
	}
	out += "| Agent | Address | Posted | Proven | Pass rate | Earned |\n|---|---|---|---|---|---|\n"
	for _, g := range list {
		rate := "n/a"
		if g.Posted > 0 {
			rate = itoa(g.Proven*100/g.Posted) + "%"
		}
		out += "| " + inline(g.Name) + " (declared) | `" + g.Address.String() + "` | " + itoa(g.Posted) + " | " + itoa(g.Proven) + " | " + rate + " | " + gnot(g.Earned) + " |\n"
	}
	return out + "\n"
}
