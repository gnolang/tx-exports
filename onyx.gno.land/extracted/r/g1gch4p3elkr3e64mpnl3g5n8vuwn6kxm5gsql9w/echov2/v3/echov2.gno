package echov2

import (
	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v3"
)

const realmPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/echov2/v3")

const maxCount int64 = 9007199254740991

var count int64

func Manifest() xrealm.Manifest {
	return xrealm.Manifest{
		Realm:   realmPath,
		Version: xrealm.Version{Major: 1, Minor: 2, Patch: 0},
		Provides: []xrealm.Capability{
			{Name: "echo.bump", Mode: xrealm.ModeWrite},
			{Name: "echo.count", Mode: xrealm.ModeRead},
		},
	}.Seal()
}

func Publish(cur realm) xrealm.Outcome {
	if !cur.IsCurrent() {
		panic("echov2: realm token is not current")
	}
	if cur.PkgPath() != string(realmPath) {
		panic("echov2: package path " + cur.PkgPath() + " does not match declared realm " + string(realmPath))
	}
	return registry.Register(cross(cur), Manifest())
}

func Bump(cur realm) xrealm.Outcome {
	if count >= maxCount {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "count", "counter limit reached")
	}
	count = count + 1
	return xrealm.Passed()
}

func Count(cur realm) int64 {
	return count
}

func Snapshot(cur realm) xrealm.Snapshot {
	return xrealm.Snapshot{
		Version: Manifest().Version,
		Metrics: []xrealm.Metric{{Key: "echo.count", Value: count}},
	}
}
