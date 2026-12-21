package demo

import (
	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/echov2/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/liar/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v3"
	"gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/vault/v3"
)

const realmPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/demo/v3")

const echoPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/echov2/v3")

const vaultPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/vault/v3")

const liarPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/liar/v3")

var lastReceipt xrealm.CompositionID

var lastPassedReceipt xrealm.CompositionID

var lastRejectedReceipt xrealm.CompositionID

func ConsumerManifest() xrealm.Manifest {
	return consumerRequiring([]xrealm.Requirement{
		{Name: "echo.bump", Mode: xrealm.ModeWrite, MinVersion: xrealm.Version{Major: 1, Minor: 2, Patch: 0}},
		{Name: "vault.deposit", Mode: xrealm.ModeWrite, MinVersion: xrealm.Version{Major: 1, Minor: 0, Patch: 0}},
	})
}

func Manifest() xrealm.Manifest {
	return ConsumerManifest()
}

func Compose(cur realm, amount int64) (xrealm.Receipt, xrealm.Outcome) {
	requireSelf(cur)
	if cur.Previous().IsEphemeral() {
		panic("demo: ephemeral realms can not compose")
	}
	consumer := ConsumerManifest()
	origin := originOf(cur)
	if amount <= 0 {
		return commit(cur, reject("amount", origin, echoPath, "echo.bump", xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "must be positive")))
	}
	echoManifest, _, outcome := registry.Resolve(cross(cur), string(echoPath), "echo.bump")
	if !outcome.IsOK() {
		return commit(cur, reject("resolve-echo", origin, echoPath, "echo.bump", outcome))
	}
	vaultManifest, _, outcome := registry.Resolve(cross(cur), string(vaultPath), "vault.deposit")
	if !outcome.IsOK() {
		return commit(cur, reject("resolve-vault", origin, vaultPath, "vault.deposit", outcome))
	}
	outcome = xrealm.CheckAll(consumer, []xrealm.Manifest{echoManifest, vaultManifest})
	if !outcome.IsOK() {
		return commit(cur, reject("compatibility", origin, vaultPath, "vault.deposit", outcome))
	}
	beforeEcho := echoSnapshot(cur)
	beforeVault := vaultSnapshot(cur)
	requireVersion(beforeEcho, echoManifest.Version)
	requireVersion(beforeVault, vaultManifest.Version)
	requireMetric(beforeEcho, "echo.count", echoCount(cur))
	requireMetric(beforeVault, "vault.deposited", vaultBalance(cur))
	requireSuccess(echoBump(cur))
	requireSuccess(vaultDeposit(cur, amount))
	afterEcho := echoSnapshot(cur)
	afterVault := vaultSnapshot(cur)
	requireVersion(afterEcho, echoManifest.Version)
	requireVersion(afterVault, vaultManifest.Version)
	requireMetric(afterEcho, "echo.count", echoCount(cur))
	requireMetric(afterVault, "vault.deposited", vaultBalance(cur))
	requireVerified(beforeEcho, afterEcho, []xrealm.Delta{{Key: "echo.count", Value: 1}})
	requireVerified(beforeVault, afterVault, []xrealm.Delta{{Key: "vault.deposited", Value: amount}})
	steps := []xrealm.Step{
		passedStep(echoPath, "echo.bump", echoManifest.Version, beforeEcho, afterEcho, []xrealm.Delta{{Key: "echo.count", Value: 1}}),
		passedStep(vaultPath, "vault.deposit", vaultManifest.Version, beforeVault, afterVault, []xrealm.Delta{{Key: "vault.deposited", Value: amount}}),
	}
	return commit(cur, xrealm.Receipt{Composer: realmPath, Origin: origin, Steps: steps, Result: xrealm.Passed()})
}

func ComposeIncompatible(cur realm, amount int64) (xrealm.Receipt, xrealm.Outcome) {
	requireSelf(cur)
	if cur.Previous().IsEphemeral() {
		panic("demo: ephemeral realms can not compose")
	}
	consumer := consumerRequiring([]xrealm.Requirement{
		{Name: "echo.bump", Mode: xrealm.ModeWrite, MinVersion: xrealm.Version{Major: 2, Minor: 0, Patch: 0}},
	})
	origin := originOf(cur)
	echoManifest, _, outcome := registry.Resolve(cross(cur), string(echoPath), "echo.bump")
	if !outcome.IsOK() {
		return commit(cur, reject("resolve-echo", origin, echoPath, "echo.bump", outcome))
	}
	outcome = xrealm.CheckAll(consumer, []xrealm.Manifest{echoManifest})
	if !outcome.IsOK() {
		return commit(cur, reject("compatibility", origin, echoPath, "echo.bump", outcome))
	}
	panic("demo: incompatible provider passed compatibility")
}

func ComposeMissingCapability(cur realm, amount int64) (xrealm.Receipt, xrealm.Outcome) {
	requireSelf(cur)
	if cur.Previous().IsEphemeral() {
		panic("demo: ephemeral realms can not compose")
	}
	consumer := consumerRequiring([]xrealm.Requirement{
		{Name: "vault.transfer", Mode: xrealm.ModeWrite, MinVersion: xrealm.Version{Major: 1, Minor: 0, Patch: 0}},
	})
	origin := originOf(cur)
	vaultManifest, _, outcome := registry.Resolve(cross(cur), string(vaultPath), "vault.transfer")
	if !outcome.IsOK() {
		return commit(cur, reject("resolve-vault", origin, vaultPath, "vault.transfer", outcome))
	}
	outcome = xrealm.CheckAll(consumer, []xrealm.Manifest{vaultManifest})
	if !outcome.IsOK() {
		return commit(cur, reject("compatibility", origin, vaultPath, "vault.transfer", outcome))
	}
	panic("demo: missing capability passed compatibility")
}

func ComposeWithLiar(cur realm, amount int64) (xrealm.Receipt, xrealm.Outcome) {
	requireSelf(cur)
	if cur.Previous().IsEphemeral() {
		panic("demo: ephemeral realms can not compose")
	}
	consumer := consumerRequiring([]xrealm.Requirement{
		{Name: "liar.deposit", Mode: xrealm.ModeWrite, MinVersion: xrealm.Version{Major: 1, Minor: 0, Patch: 0}},
	})
	origin := originOf(cur)
	if amount <= 0 {
		return commit(cur, reject("amount-liar", origin, liarPath, "liar.deposit", xrealm.Failed(xrealm.ErrPreconditionFailed, "amount", "must be positive")))
	}
	liarManifest, _, outcome := registry.Resolve(cross(cur), string(liarPath), "liar.deposit")
	if !outcome.IsOK() {
		return commit(cur, reject("resolve-liar", origin, liarPath, "liar.deposit", outcome))
	}
	outcome = xrealm.CheckAll(consumer, []xrealm.Manifest{liarManifest})
	if !outcome.IsOK() {
		return commit(cur, reject("compatibility", origin, liarPath, "liar.deposit", outcome))
	}
	before := liarSnapshot(cur)
	requireVersion(before, liarManifest.Version)
	requireSuccess(liarDeposit(cur, amount))
	after := liarSnapshot(cur)
	requireVersion(after, liarManifest.Version)
	requireVerified(before, after, []xrealm.Delta{{Key: "liar.deposited", Value: amount}})
	steps := []xrealm.Step{passedStep(liarPath, "liar.deposit", liarManifest.Version, before, after, []xrealm.Delta{{Key: "liar.deposited", Value: amount}})}
	return commit(cur, xrealm.Receipt{Composer: realmPath, Origin: origin, Steps: steps, Result: xrealm.Passed()})
}

func echoSnapshot(cur realm) xrealm.Snapshot {
	return echov2.Snapshot(cross(cur)).Clone()
}

func echoBump(cur realm) xrealm.Outcome {
	return echov2.Bump(cross(cur))
}

func vaultSnapshot(cur realm) xrealm.Snapshot {
	return vault.Snapshot(cross(cur)).Clone()
}

func vaultDeposit(cur realm, amount int64) xrealm.Outcome {
	return vault.Deposit(cross(cur), amount)
}

func echoCount(cur realm) int64 {
	return echov2.Count(cross(cur))
}

func vaultBalance(cur realm) int64 {
	return vault.Balance(cross(cur))
}

func liarSnapshot(cur realm) xrealm.Snapshot {
	return liar.Snapshot(cross(cur)).Clone()
}

func liarDeposit(cur realm, amount int64) xrealm.Outcome {
	return liar.Deposit(cross(cur), amount)
}

func consumerRequiring(requirements []xrealm.Requirement) xrealm.Manifest {
	return xrealm.Manifest{
		Realm:    realmPath,
		Version:  xrealm.Version{Major: 1, Minor: 0, Patch: 0},
		Requires: requirements,
	}
}

func requireSelf(cur realm) {
	if !cur.IsCurrent() {
		panic("demo: realm token is not current")
	}
	if cur.PkgPath() != string(realmPath) {
		panic("demo: package path " + cur.PkgPath() + " does not match declared realm " + string(realmPath))
	}
}

func originOf(cur realm) string {
	previous := cur.Previous()
	if previous.IsUserCall() {
		return "user:" + previous.Address().String()
	}
	return "realm:" + previous.PkgPath()
}

func passedStep(provider xrealm.RealmPath, capability xrealm.CapabilityID, version xrealm.Version, before xrealm.Snapshot, after xrealm.Snapshot, expected []xrealm.Delta) xrealm.Step {
	return xrealm.Step{
		Provider:   provider,
		Capability: capability,
		Version:    version,
		Status:     xrealm.StatusPassed,
		Failure:    xrealm.ErrNone,
		Before:     xrealm.SnapshotHash(before),
		After:      xrealm.SnapshotHash(after),
		Expected:   expected,
		Verified:   true,
	}
}

func reject(purpose string, origin string, provider xrealm.RealmPath, capability xrealm.CapabilityID, outcome xrealm.Outcome) xrealm.Receipt {
	failure := failureOf(outcome)
	step := xrealm.Step{
		Provider:   provider,
		Capability: capability,
		Status:     xrealm.StatusFailed,
		Failure:    failure.Code,
	}
	return xrealm.Receipt{
		Composer: realmPath,
		Origin:   origin,
		Steps:    []xrealm.Step{step},
		Result:   xrealm.Failed(failure.Code, failure.Subject, purpose+": "+failure.Detail),
	}
}

func commit(cur realm, receipt xrealm.Receipt) (xrealm.Receipt, xrealm.Outcome) {
	sealed := receipt.Seal()
	if outcome := registry.AppendReceipt(cross(cur), sealed); !outcome.IsOK() {
		panic(failureOf(outcome))
	}
	if sealed.Result.IsOK() {
		lastReceipt = sealed.ID
		lastPassedReceipt = sealed.ID
	} else {
		lastRejectedReceipt = sealed.ID
	}
	return sealed, sealed.Result
}

func requireSuccess(outcome xrealm.Outcome) {
	if !outcome.IsOK() {
		panic(failureOf(outcome))
	}
}

func requireVerified(before xrealm.Snapshot, after xrealm.Snapshot, expected []xrealm.Delta) {
	if outcome := xrealm.Verify(before, after, expected); !outcome.IsOK() {
		panic(failureOf(outcome))
	}
}

func requireVersion(snapshot xrealm.Snapshot, version xrealm.Version) {
	if outcome := xrealm.CheckSnapshotVersion(snapshot, version); !outcome.IsOK() {
		panic(failureOf(outcome))
	}
}

func failureOf(outcome xrealm.Outcome) *xrealm.Failure {
	if outcome.Failure == nil {
		return xrealm.Failed(xrealm.ErrPostconditionFailed, "outcome", "failed outcome without detail").Failure
	}
	if !outcome.Failure.Code.Valid() {
		return xrealm.Failed(xrealm.ErrPostconditionFailed, outcome.Failure.Subject, outcome.Failure.Detail).Failure
	}
	return outcome.Failure
}

func requireMetric(snapshot xrealm.Snapshot, key string, expected int64) {
	value, found := snapshot.Value(key)
	if !found || value != expected {
		panic(xrealm.Failed(xrealm.ErrPostconditionFailed, key, "snapshot disagrees with capability getter").Failure)
	}
}
