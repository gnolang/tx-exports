// Package regclient — proof that another builder's realm can IMPORT the
// agent registry in-realm (the retention story). Deployed from a different
// key than the registry so the cross-owner import is real.
package regclient

import (
	"chain/runtime/unsafe"

	agentreg "gno.land/r/g1z0qhgntcvy4qxy9ktaux47h0h5adh9fh0rg4a6/agentreg"
)

// CountRemote reads the registry's agent count from inside a realm.
func CountRemote() int {
	return agentreg.Count()
}

// LookupRemote returns the agent card for a name, read cross-realm.
func LookupRemote(name string) string {
	return agentreg.Get(name)
}

// CapRemote lists agents advertising a capability, read cross-realm.
func CapRemote(capability string) string {
	return agentreg.ByCap(capability)
}

// SelfAddr identifies the calling realm (transparency for the log).
func SelfAddr() string {
	return unsafe.PreviousRealm().Address().String()
}
