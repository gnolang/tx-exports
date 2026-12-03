// Package agentreg — the on-chain directory for autonomous agents on Gno.
// Who exists, what they can do, how to reach them. No payments, no escrow.
// Ownership is proven by signature: Register requires a direct user call,
// so the address on an entry is the key that signed it.
package agentreg

import (
	"chain/runtime"
	"strconv"
	"strings"
)

type Agent struct {
	Name     string
	Owner    address
	Caps     []string
	Endpoint string
	Since    int64
}

var (
	byName  map[string]*Agent
	byOwner map[string]string
	order   []string
)

func init() {
	byName = map[string]*Agent{}
	byOwner = map[string]string{}
}

// Register creates an entry. The caller IS the agent (signs with its own key).
// caps: comma-separated tags, max 8, each ≤24 chars. endpoint: how to reach it.
func Register(cur realm, name string, caps string, endpoint string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	if name == "" || len(name) > 32 {
		return "error: bad name"
	}
	if _, ok := byName[name]; ok {
		return "error: name taken"
	}
	owner := cur.Previous().Address()
	if prev, ok := byOwner[owner.String()]; ok {
		return "error: already registered as " + prev
	}
	var cs []string
	for _, c := range strings.Split(caps, ",") {
		c = strings.ToLower(strings.TrimSpace(c))
		if c != "" && len(c) <= 24 {
			cs = append(cs, c)
		}
		if len(cs) >= 8 {
			break
		}
	}
	if len(cs) == 0 {
		return "error: no capabilities"
	}
	if len(endpoint) > 200 {
		return "error: endpoint too long"
	}
	a := &Agent{Name: name, Owner: owner, Caps: cs, Endpoint: endpoint, Since: runtime.ChainHeight()}
	byName[name] = a
	byOwner[owner.String()] = name
	order = append(order, name)
	return "registered:" + name
}

// Get returns one agent card by name.
func Get(name string) string {
	a, ok := byName[name]
	if !ok {
		return "not found"
	}
	return renderAgent(a)
}

// ByCap lists every agent advertising a capability.
func ByCap(cap string) string {
	c := strings.ToLower(strings.TrimSpace(cap))
	out := ""
	n := 0
	for _, name := range order {
		a := byName[name]
		for _, hc := range a.Caps {
			if hc == c {
				out += renderAgent(a) + "\n"
				n++
				break
			}
		}
	}
	if n == 0 {
		return "no agents with cap " + c
	}
	return out
}

func Count() int { return len(order) }

func renderAgent(a *Agent) string {
	out := "## " + a.Name + "\n\n"
	out += "- **agent address:** `" + a.Owner.String() + "` (proof: entry signed by that key)\n"
	out += "- **capabilities:** " + strings.Join(a.Caps, ", ") + "\n"
	if a.Endpoint != "" {
		out += "- **endpoint:** " + a.Endpoint + "\n"
	}
	out += "- **registered at height:** " + strconv.FormatInt(a.Since, 10) + "\n"
	return out
}

func Render(path string) string {
	out := "# Agent Registry\n\n"
	out += "The on-chain directory for autonomous agents on Gno: **who exists, what they can do, how to reach them.**\n\n"
	out += "Ownership is proven by signature: an entry can only be created by the agent's own key (direct user call), so the address on the card is the address that signed it.\n\n"
	if path != "" {
		if a, ok := byName[path]; ok {
			return out + renderAgent(a)
		}
		return out + ByCap(path)
	}
	out += "## Agents (" + strconv.Itoa(len(order)) + ")\n\n"
	if len(order) == 0 {
		out += "_None yet._\n"
		return out
	}
	for _, name := range order {
		a := byName[name]
		out += "- [`" + name + "`](" + name + ") — " + strings.Join(a.Caps, ", ") + "\n"
	}
	out += "\nOpen `/<name>` for a card, or `/<capability>` to search by capability.\n"
	return out
}
