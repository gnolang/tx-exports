package watchdog

import "chain/runtime/unsafe"

var selfAddr address

func init() { selfAddr = unsafe.CurrentRealm().Address() }

// Address returns this realm's address: add it as a maintainer on the
// Beacon page so the realm can report its own health.
func Address() string { return selfAddr.String() }

var (
	statusWeb = "/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/beacon"
	selfWeb   = "/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/watchdog"
)
