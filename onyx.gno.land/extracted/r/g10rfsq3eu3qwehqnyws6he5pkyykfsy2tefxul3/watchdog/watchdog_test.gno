package watchdog

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/beacon"
	"gno.land/p/nt/uassert/v0"
)

func TestWatchdog(cur realm, t *testing.T) {
	owner := testutils.TestAddress("owner")
	self := chain.PackageAddress("gno.land/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/watchdog")

	testing.SetRealm(testing.NewUserRealm(owner))
	beacon.CreatePage(cross(cur), Slug, "Beacon", "", Component)
	beacon.EnableHeartbeat(cross(cur), Slug, Component, 60)

	// Not yet a maintainer: the realm is rejected.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "beacon: "+self.String()+" is not a maintainer of beacon", func() { Ping(cross(cur)) })

	beacon.AddMaintainer(cross(cur), Slug, self)
	Ping(cross(cur))
	uassert.Equal(t, 1, pings)
	uassert.Equal(t, "ok at height 123", GuardedAction(cross(cur)))

	// Silence -> stale -> guarded action refuses.
	testing.SkipHeights(20)
	uassert.Equal(t, beacon.MajorOutage, beacon.ComponentStatus(Slug, Component))
	uassert.AbortsWithMessage(t, cur, "watchdog: dependency beacon is major_outage, refusing to act", func() { GuardedAction(cross(cur)) })

	Ping(cross(cur))
	uassert.True(t, beacon.IsOperational(Slug))

	id := ReportFailure(cross(cur), "Oracle read returned stale data")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, beacon.Degraded, beacon.OverallStatus(Slug))
}
