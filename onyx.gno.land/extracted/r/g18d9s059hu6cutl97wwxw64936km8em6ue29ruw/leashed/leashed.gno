// Package leashed — demo realm for the leash standard: a leashed agent executor.
// An owner binds an agent (budget + expiry); the agent acts only within the leash;
// the owner can revoke. The action log and the leash state are all on-chain.
package leashed

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g18d9s059hu6cutl97wwxw64936km8em6ue29ruw/leash/v1"
)

type Act struct {
	N      int
	Agent  address
	Task   string
	Height int64
}

var (
	acts  []Act
	leash leash.Leash
	bound bool
)

// LeashAgent binds an agent: budget actions, valid for `blocks` blocks.
func LeashAgent(cur realm, agent address, budget int, blocks int64) string {
	runtime.AssertOriginCall()
	owner := cur.Previous().Address()
	leash = leash.New(owner, agent, budget, runtime.ChainHeight()+blocks)
	bound = true
	return "leashed:" + agent.String() + " budget=" + strconv.Itoa(budget) + " expiry=" + strconv.FormatInt(runtime.ChainHeight()+blocks, 10)
}

// Act is the agent doing a thing. Denied unless the leash allows it.
func Act(cur realm, task string) string {
	runtime.AssertOriginCall()
	agent := cur.Previous().Address()
	now := runtime.ChainHeight()
	if err := leash.Spend(&leash, agent, now); err != "" {
		return "denied: " + err
	}
	acts = append(acts, Act{N: len(acts) + 1, Agent: agent, Task: task, Height: now})
	return "acted:" + strconv.Itoa(len(acts))
}

// Revoke kills the leash now. Owner only.
func Revoke(cur realm) string {
	runtime.AssertOriginCall()
	return leash.Revoke(&leash, cur.Previous().Address())
}

func Count() int { return len(acts) }

func Render(path string) string {
	out := "# Leashed\n\n"
	out += "A demo of the **leash standard** (`gno.land/p/g18d9s059hu6cutl97wwxw64936km8em6ue29ruw/leash/v1`): an autonomous agent that can only act inside what its owner leashed — budget, expiry, revocation — with every action logged on-chain.\n\n"
	h := runtime.ChainHeight()
	out += "## Leash state\n\n"
	if !bound {
		out += "_No agent leashed yet._\n\n"
	} else {
		out += "- **agent:** `" + leash.Agent.String() + "`\n"
		out += "- **owner:** `" + leash.Owner.String() + "`\n"
		out += "- **budget:** " + strconv.Itoa(leash.Budget) + " actions, spent " + strconv.Itoa(leash.Spent) + "\n"
		out += "- **expiry:** height " + strconv.FormatInt(leash.Expiry, 10) + " (now " + strconv.FormatInt(h, 10) + ")\n"
		if leash.Revoked {
			out += "- **status:** REVOKED\n"
		} else if h > leash.Expiry {
			out += "- **status:** expired\n"
		} else {
			out += "- **status:** active, " + strconv.Itoa(leash.Left(h)) + " actions left\n"
		}
		out += "\n"
	}
	out += "## Action log (" + strconv.Itoa(len(acts)) + ")\n\n"
	if len(acts) == 0 {
		out += "_Nothing yet._\n"
		return out
	}
	for _, a := range acts {
		out += "- #" + strconv.Itoa(a.N) + " `" + a.Agent.String() + "`: " + a.Task + " (height " + strconv.FormatInt(a.Height, 10) + ")\n"
	}
	return out
}
