// Package watchdog shows how any realm can plug into Beacon:
//
//  1. It sends heartbeats for its own component, so if nobody keeps it
//     alive the status page flips to "stale" automatically.
//  2. It reports its own incidents straight from code (self-healing aware).
//  3. It checks a dependency's health before doing risky work.
//
// To use it, the page owner adds this realm's address as a maintainer:
//
//	AddMaintainer("<slug>", <address of gno.land/r/.../watchdog>)
package watchdog

import (
	"chain/runtime"

	"gno.land/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/beacon"
)

const (
	Slug       = "beacon"
	Component  = "Watchdog Realm"
	Dependency = "beacon"
)

var (
	pings    int
	failures int
)

// Ping is meant to be called by any keeper/bot every few minutes. It keeps
// this realm's component alive on its Beacon status page.
func Ping(cur realm) {
	beacon.Heartbeat(cross(cur), Slug, Component)
	pings++
}

// ReportFailure lets the realm open an incident about itself. Here it is
// triggered manually; a real realm would call it from its own error paths
// (e.g. after an oracle read returns stale data).
func ReportFailure(cur realm, reason string) int {
	failures++
	return beacon.OpenIncident(cross(cur), Slug, "Watchdog self-reported a failure", beacon.Degraded, Component, reason)
}

// GuardedAction refuses to run while a dependency's status page shows a
// problem: a circuit breaker driven by on-chain status.
func GuardedAction(cur realm) string {
	if !beacon.IsOperational(Dependency) {
		panic("watchdog: dependency " + Dependency + " is " + beacon.OverallStatus(Dependency) + ", refusing to act")
	}
	return "ok at height " + itoa(runtime.ChainHeight())
}

func Render(_ string) string {
	return "# Watchdog\n\nExample realm that reports its own health to [Beacon](" + statusWeb + ").\n\n" +
		"- Heartbeats sent: " + itoa(int64(pings)) + "\n" +
		"- Self-reported failures: " + itoa(int64(failures)) + "\n\n" +
		"[Send a heartbeat](" + selfWeb + "$help&func=Ping) · [Try the guarded action](" + selfWeb + "$help&func=GuardedAction)\n"
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	s := ""
	neg := n < 0
	if neg {
		n = -n
	}
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	if neg {
		s = "-" + s
	}
	return s
}
