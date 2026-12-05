// Package agentregv2 — registry with revoke and replace, added for Gate B.
// Same data model as agentreg, new path per spike rules.
package agentregv2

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

// Register creates an entry. The caller IS the agent.
// One entry per key. endpoint, when set, must look like "<pkgpath>:<Func>".
func Register(cur realm, name string, caps string, endpoint string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	owner := cur.Previous().Address().String()
	if prev, ok := byOwner[owner]; ok {
		return "error: already registered as " + prev
	}
	a, err := build(name, caps, endpoint, cur.Previous().Address())
	if err != "" {
		return err
	}
	byName[name] = a
	byOwner[owner] = name
	order = append(order, name)
	return "registered:" + name
}

// Replace rewrites the caller's entry (same key, new name/caps/endpoint).
func Replace(cur realm, name string, caps string, endpoint string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	owner := cur.Previous().Address().String()
	old, ok := byOwner[owner]
	if !ok {
		return "error: not registered"
	}
	a, err := build(name, caps, endpoint, cur.Previous().Address())
	if err != "" {
		return err
	}
	if name != old {
		if _, taken := byName[name]; taken {
			return "error: name taken"
		}
		delete(byName, old)
		for i, n := range order {
			if n == old {
				order[i] = name
				break
			}
		}
	}
	a.Since = runtime.ChainHeight()
	byName[name] = a
	byOwner[owner] = name
	return "replaced:" + name
}

// Revoke removes the caller's entry. The directory forgets the agent.
func Revoke(cur realm) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only user-call")
	}
	owner := cur.Previous().Address().String()
	name, ok := byOwner[owner]
	if !ok {
		return "error: not registered"
	}
	delete(byName, name)
	delete(byOwner, owner)
	for i, n := range order {
		if n == name {
			order = append(order[:i], order[i+1:]...)
			break
		}
	}
	return "revoked:" + name
}

func build(name string, caps string, endpoint string, owner address) (*Agent, string) {
	if name == "" || len(name) > 32 {
		return nil, "error: bad name"
	}
	if _, ok := byName[name]; ok {
		return nil, "error: name taken"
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
		return nil, "error: no capabilities"
	}
	if endpoint != "" {
		if len(endpoint) > 120 || !strings.Contains(endpoint, ":") {
			return nil, "error: bad endpoint (want <pkgpath>:<Func>)"
		}
	}
	return &Agent{Name: name, Owner: owner, Caps: cs, Endpoint: endpoint, Since: 0}, ""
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
func ByCap(capability string) string {
	c := strings.ToLower(strings.TrimSpace(capability))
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
	out := "# Agent Registry v2\n\n"
	out += "On-chain directory for autonomous agents: who exists, what they do, how to reach them.\n"
	out += "Agents register with their own key, replace their card, or revoke it.\n\n"
	if path != "" {
		if a, ok := byName[path]; ok {
			return out + renderAgent(a)
		}
		return out + ByCap(path)
	}
	out += "## Agents (" + strconv.Itoa(len(order)) + ")\n\n"
	if len(order) == 0 {
		return out + "_None yet._\n"
	}
	for _, name := range order {
		out += "- [`" + name + "`](" + name + ") — " + strings.Join(byName[name].Caps, ", ") + "\n"
	}
	return out
}
