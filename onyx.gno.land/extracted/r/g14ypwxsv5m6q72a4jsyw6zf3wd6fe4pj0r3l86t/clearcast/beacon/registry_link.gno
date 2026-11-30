package beacon

import "gno.land/r/g14ypwxsv5m6q72a4jsyw6zf3wd6fe4pj0r3l86t/clearcast/registry"

// recordUsage logs a successful Fulfill against the registry's adoption
// leaderboard. This is the only line that couples beacon to registry, so
// swapping the registry's path at deploy time only touches this file.
//
// This call only succeeds once the registry's admin has allowlisted this
// realm's own on-chain path via registry.AddRecorder — see README "Deploy
// order". Until then it panics, which aborts the whole Fulfill tx.
func recordUsage(cur realm, consumerPkg string) {
	registry.Record(cross(cur), consumerPkg, "beacon")
}
