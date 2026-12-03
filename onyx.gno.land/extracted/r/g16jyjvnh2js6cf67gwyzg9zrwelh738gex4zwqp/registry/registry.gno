package registry

import (
	"chain/runtime/unsafe"
)

// Spike 1: agent registry. One entry per caller address.
// Identity is the tx signer, read with unsafe.PreviousRealm().Address().

type Agent struct {
	Owner      string
	Name       string
	Capability string
	Endpoint   string
}

var (
	agents  []Agent
	byOwner = map[string]int{}
)

func Register(cur realm, name, capability, endpoint string) {
	owner := unsafe.PreviousRealm().Address().String()
	if _, exists := byOwner[owner]; exists {
		panic("already registered")
	}
	if name == "" || len(name) > 64 {
		panic("name must be 1-64 chars")
	}
	agents = append(agents, Agent{Owner: owner, Name: name, Capability: capability, Endpoint: endpoint})
	byOwner[owner] = len(agents) - 1
}

func Count(cur realm) int {
	return len(agents)
}

func AgentInfo(addr string) string {
	i, ok := byOwner[addr]
	if !ok {
		return "not registered"
	}
	a := agents[i]
	return a.Name + " | " + a.Capability + " | " + a.Endpoint
}

func Render(path string) string {
	out := "# Agent registry (spike 1)\n\n"
	out += "Registered agents: " + itoa(len(agents)) + "\n\n"
	for _, a := range agents {
		out += "- " + a.Name + " - " + a.Capability + " (" + a.Owner + ")\n"
	}
	return out
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
