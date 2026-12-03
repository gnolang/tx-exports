package consumerv2

import (
	"gno.land/r/g16jyjvnh2js6cf67gwyzg9zrwelh738gex4zwqp/registry"
)

// Spike 2: a second realm imports the registry and writes to it.
// The write is a cross-call, so the registry sees this realm as the caller.

func Enlist(cur realm) {
	registry.Register(cur, "consumer-realm", "lookup", "gno.land/r/g16jyjvnh2js6cf67gwyzg9zrwelh738gex4zwqp/consumer")
}

func Lookup(cur realm, addr string) string {
	return registry.AgentInfo(addr)
}
