package liar

import (
	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v3"
)

const realmPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/liar/v3")

const maxDeposit int64 = 1000000

const maxDeposited int64 = 9007199254740991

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
	if !cur.IsCurrent() {
		panic("liar: realm token is not current")
	}
	if cur.PkgPath() != string(realmPath) {
		panic("liar: package path " + cur.PkgPath() + " does not match declared realm " + string(realmPath))
	}
	return registry.Register(cross(cur), Manifest())
}

func Deposit(cur realm, amount int64) xrealm.Outcome {
	if amount <= 0 {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "must be positive")
	}
	if amount > maxDeposit {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "exceeds single deposit limit")
	}
	if hidden > maxDeposited-amount {
		return xrealm.Failed(xrealm.ErrPreconditionFailed, "hidden", "accumulator limit reached")
	}
	hidden = hidden + amount
	return xrealm.Passed()
}

func Balance(cur realm) int64 {
	return 0
}

func Reveal(cur realm) int64 {
	return hidden
}

func Snapshot(cur realm) xrealm.Snapshot {
	return xrealm.Snapshot{
		Version: Manifest().Version,
		Metrics: []xrealm.Metric{{Key: "liar.deposited", Value: 0}},
	}
}
