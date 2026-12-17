package vault

import (
	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v2"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v2"
)

const realmPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/vault/v2")

const maxDeposit int64 = 1000000

var deposited int64

func Manifest() xrealm.Manifest {
	return xrealm.Manifest{
		Realm:   realmPath,
		Version: xrealm.Version{Major: 1, Minor: 0, Patch: 0},
		Provides: []xrealm.Capability{
			{Name: "vault.deposit", Mode: xrealm.ModeWrite},
			{Name: "vault.balance", Mode: xrealm.ModeRead},
		},
	}.Seal()
}

func Publish(cur realm) xrealm.Outcome {
	return registry.Register(cross(cur), Manifest())
}

func Deposit(cur realm, amount int64) xrealm.Outcome {
	if amount <= 0 {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "must be positive")
	}
	if amount > maxDeposit {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "exceeds single deposit limit")
	}
	deposited = deposited + amount
	return xrealm.Passed()
}

func Balance(cur realm) int64 {
	return deposited
}

func Snapshot(cur realm) xrealm.Snapshot {
	return xrealm.Snapshot{
		Version: Manifest().Version,
		Metrics: []xrealm.Metric{{Key: "vault.deposited", Value: deposited}},
	}
}
