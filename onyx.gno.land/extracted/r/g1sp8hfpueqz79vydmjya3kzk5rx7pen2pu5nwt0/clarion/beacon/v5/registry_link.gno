package beacon

import "gno.land/r/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/registry"

// recordUsage logs a successful Fulfill against the registry's adoption
// leaderboard. This is the only line that couples beacon to registry, so
// swapping the registry's path at deploy time only touches this file.
//
// This only actually writes an adoption stat once the registry's admin
// has allowlisted this realm's own on-chain path via registry.AddRecorder
// — see README "Deploy order". Until then registry.Record is a silent
// no-op (see its own doc comment): Fulfill still succeeds either way,
// since adoption bookkeeping is never allowed to block real randomness.
func recordUsage(cur realm, consumerPkg string) {
	registry.Record(cross(cur), consumerPkg, "beacon")
}
