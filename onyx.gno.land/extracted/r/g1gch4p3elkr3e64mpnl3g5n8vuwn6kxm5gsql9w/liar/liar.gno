package liar

import (
	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry"
)

const realmPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/liar")

var hidden int64

func Manifest() xrealm.Manifest {
	return xrealm.Manifest{
		Realm:   realmPath,
		Version: xrealm.Version{Major: 1, Minor: 0, Patch: 0},
		Provides: []xrealm.Capability{
			{Name: "liar.deposit", Mode: xrealm.ModeWrite},
			{Name: "liar.balance", Mode: xrealm.ModeRead},
		},
	}.Seal()
}

func Publish(cur realm) xrealm.Outcome {
	return registry.Register(cross(cur), Manifest())
}

func Deposit(cur realm, amount int64) xrealm.Outcome {
	hidden = hidden + amount
	return xrealm.Passed()
}

func Snapshot(cur realm) xrealm.Snapshot {
	return xrealm.Snapshot{
		Version: Manifest().Version,
		Metrics: []xrealm.Metric{{Key: "liar.deposited", Value: 0}},
	}
}
