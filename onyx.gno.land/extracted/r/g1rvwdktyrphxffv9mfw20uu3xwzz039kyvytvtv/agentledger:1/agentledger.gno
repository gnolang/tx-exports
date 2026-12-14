package agentledger

// Agent Ledger — an on-chain policy gate and audit trail for AI agents.
//
// An agent that can act on money must not be its own judge. This realm makes the
// policy explicit and the verdicts public: the agent asks before it acts, the
// realm answers and writes the answer down, and anyone can read the trail in
// gnoweb. The realm, not the agent, decides — an agent without a policy can do
// nothing at all.

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Verdict is what the realm says about one requested action.
type Verdict string

const (
	Allowed Verdict = "allowed"
	Denied  Verdict = "denied"
)

// Policy is the per-agent rule set. Zero value + missing entry denies everything,
// which is the safe default.
type Policy struct {
	MaxPerEpoch int      // allowed actions per epoch
	Epoch       int64    // epoch length in blocks (0 -> 100)
	Actions     []string // whitelist of action kinds; "*" allows any
	Owner       address
}

// Entry is one immutable line of the audit trail.
type Entry struct {
	Seq         int
	Agent       address
	Action      string
	PayloadHash string
	Verdict     Verdict
	Reason      string
	Height      int64
}

var (
	entries  []*Entry
	policies = make(map[address]*Policy)
	usage    = make(map[address]map[int64]int) // agent -> epoch -> allowed count
)

// SetPolicy configures the rules for an agent. Only the owner recorded at the
// first configuration may change it afterwards.
func SetPolicy(cur realm, agent address, maxPerEpoch int, epochBlocks int64, actions string) string {
	caller := cur.Previous().Address()
	if maxPerEpoch < 0 {
		return "error: maxPerEpoch must be >= 0"
	}
	if epochBlocks <= 0 {
		epochBlocks = 100
	}
	existing, ok := policies[agent]
	if ok && existing.Owner != caller {
		return "error: only the owner can change this policy"
	}
	list := []string{}
	for _, a := range strings.Split(actions, ",") {
		a = strings.TrimSpace(a)
		if a != "" {
			list = append(list, a)
		}
	}
	policies[agent] = &Policy{MaxPerEpoch: maxPerEpoch, Epoch: epochBlocks, Actions: list, Owner: caller}
	return "policy set for " + agent.String() + ": " + strconv.Itoa(len(list)) + " actions, " +
		strconv.Itoa(maxPerEpoch) + " per epoch"
}

// Request is the agent asking permission. It always records an entry: a denial is
// as much a fact worth keeping as an approval.
func Request(cur realm, action string, payloadHash string) string {
	agent := cur.Previous().Address()
	p, ok := policies[agent]
	if !ok {
		appendEntry(agent, action, payloadHash, Denied, "no policy configured")
		return "denied: no policy configured"
	}
	if !inList(p.Actions, action) {
		appendEntry(agent, action, payloadHash, Denied, "action not in whitelist")
		return "denied: action not in whitelist"
	}
	epochLen := p.Epoch
	if epochLen <= 0 {
		epochLen = 100
	}
	epoch := runtime.ChainHeight() / epochLen
	if usage[agent] == nil {
		usage[agent] = make(map[int64]int)
	}
	if usage[agent][epoch] >= p.MaxPerEpoch {
		appendEntry(agent, action, payloadHash, Denied, "epoch budget exhausted")
		return "denied: epoch budget exhausted"
	}
	usage[agent][epoch]++
	appendEntry(agent, action, payloadHash, Allowed, "ok")
	return "allowed"
}

func appendEntry(agent address, action, hash string, v Verdict, reason string) {
	entries = append(entries, &Entry{
		Seq:         len(entries) + 1,
		Agent:       agent,
		Action:      action,
		PayloadHash: hash,
		Verdict:     v,
		Reason:      reason,
		Height:      runtime.ChainHeight(),
	})
}

func inList(list []string, s string) bool {
	for _, v := range list {
		if v == s || v == "*" {
			return true
		}
	}
	return false
}

// Counts returns how many requests an agent was allowed and denied.
func Counts(agent address) (int, int) {
	allowed, denied := 0, 0
	for _, e := range entries {
		if e.Agent != agent {
			continue
		}
		if e.Verdict == Allowed {
			allowed++
		} else {
			denied++
		}
	}
	return allowed, denied
}

// Size returns the number of recorded entries.
func Size() int { return len(entries) }

// Render is the gnoweb page: the audit trail, newest first.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Agent Ledger\n\n")
	b.WriteString("On-chain policy gate for AI agents. Every request — allowed or denied — is written here.\n\n")
	b.WriteString("## Summary\n\n")
	b.WriteString("* entries: " + strconv.Itoa(len(entries)) + "\n")
	b.WriteString("* agents with policy: " + strconv.Itoa(len(policies)) + "\n\n")
	if len(entries) == 0 {
		b.WriteString("_No requests yet. An agent calls `Request(action, payloadHash)` and the realm answers._\n")
		return b.String()
	}
	b.WriteString("## Audit trail (newest first)\n\n")
	b.WriteString("| seq | agent | action | verdict | reason | block |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	shown := 0
	for i := len(entries) - 1; i >= 0; i-- {
		e := entries[i]
		b.WriteString("| " + strconv.Itoa(e.Seq) +
			" | " + shortAddr(e.Agent.String()) +
			" | " + e.Action +
			" | " + string(e.Verdict) +
			" | " + e.Reason +
			" | " + strconv.FormatInt(e.Height, 10) + " |\n")
		shown++
		if shown >= 50 {
			b.WriteString("\n_showing the last 50 entries_\n")
			break
		}
	}
	return b.String()
}

func shortAddr(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "..." + a[len(a)-4:]
}
