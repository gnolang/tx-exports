package behalf

import "chain/runtime"

// sessionInfo is replaced by tests.
var sessionInfo = runtime.GetSessionInfo

func isSession() (addr address, ok bool) {
	addr, _, _, ok = sessionInfo()
	return addr, ok
}

// agentMatches reports whether the caller acts as g's agent. A session key
// must be the grant's agent and be signing for the grant's owner.
func agentMatches(cur realm, g *Grant) bool {
	prev := cur.Previous()
	pk, sess := isSession()
	if g.KeyType == "session" {
		return sess && prev.IsUser() && pk == g.Agent && prev.Address() == g.Owner
	}
	return prev.IsUser() && prev.Address() == g.Agent && !sess
}

// isMasterUser reports a direct, non-session user call from addr.
func isMasterUser(cur realm, addr address) bool {
	prev := cur.Previous()
	_, sess := isSession()
	return prev.IsUserCall() && !sess && prev.Address() == addr
}
