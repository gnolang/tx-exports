// Package bastion is the on-chain Security Governance Hub and Protected
// Realms Registry powered by gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion.
package bastion

import (
	"chain"
	"strings"
	"time"

	bastionpkg "gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion"
	"gno.land/p/nt/avl/v0"
)

// ProtectedRealm records a realm that integrates Bastion security primitives.
type ProtectedRealm struct {
	PkgPath      string
	Label        string
	Description  string
	RegisteredBy address
	RegisteredAt int64
}

var (
	guard    *bastionpkg.Guard
	registry *avl.Tree // pkgPath -> *ProtectedRealm
)

func init() {
	// Deployer address initializes the hub guard; in tests, initGuard can be called explicitly.
	registry = avl.NewTree()
}

// Bootstrap initializes the hub Guard with the caller as initial Admin.
// Can only be called once.
func Bootstrap(cur realm, name string) {
	if guard != nil {
		panic("bastionhub: already bootstrapped")
	}
	caller := cur.Previous().Address()
	guard = bastionpkg.NewGuard(name, caller)

	// Default security posture: enforce PolicyUserOnly on ADMIN role to block
	// accidental cross-realm confused-deputy admin escalation.
	if err := guard.SetRolePolicy(0, cur, bastionpkg.RoleAdmin, bastionpkg.PolicyUserOnly); err != nil {
		panic(err)
	}
	// Configure a sample rate limit for registry writes (50 per hour).
	if err := guard.SetRateLimit(0, cur, "registry", 50, 3600, false); err != nil {
		panic(err)
	}
}

func mustGuard() *bastionpkg.Guard {
	if guard == nil {
		panic("bastionhub: call Bootstrap first")
	}
	return guard
}

// --- RBAC & Caller-Origin Policy ---

func GrantRole(cur realm, role string, account address, expiresAtUnix int64) {
	if err := mustGuard().GrantRoleWithExpiry(0, cur, role, account, expiresAtUnix); err != nil {
		panic(err)
	}
}

func RevokeRole(cur realm, role string, account address) {
	if err := mustGuard().RevokeRole(0, cur, role, account); err != nil {
		panic(err)
	}
}

func RenounceRole(cur realm, role string) {
	if err := mustGuard().RenounceRole(0, cur, role); err != nil {
		panic(err)
	}
}

func SetRoleAdmin(cur realm, role, adminRole string) {
	if err := mustGuard().SetRoleAdmin(0, cur, role, adminRole); err != nil {
		panic(err)
	}
}

func SetRolePolicy(cur realm, role, policyStr string) {
	policy, ok := bastionpkg.ParseCallerPolicy(policyStr)
	if !ok {
		panic("bastionhub: invalid caller policy (use ANY, USER_ONLY, REALM_ONLY)")
	}
	if err := mustGuard().SetRolePolicy(0, cur, role, policy); err != nil {
		panic(err)
	}
}

// --- Circuit Breaker & Velocity Rate Limiter ---

func Pause(cur realm, reason string) {
	if err := mustGuard().Pause(0, cur, reason); err != nil {
		panic(err)
	}
}

func Unpause(cur realm) {
	if err := mustGuard().Unpause(0, cur); err != nil {
		panic(err)
	}
}

func PauseScope(cur realm, scope, reason string) {
	if err := mustGuard().PauseScope(0, cur, scope, reason); err != nil {
		panic(err)
	}
}

func UnpauseScope(cur realm, scope string) {
	if err := mustGuard().UnpauseScope(0, cur, scope); err != nil {
		panic(err)
	}
}

func SetRateLimit(cur realm, scope string, maxAmount, windowSec int64, autoPause bool) {
	if err := mustGuard().SetRateLimit(0, cur, scope, maxAmount, windowSec, autoPause); err != nil {
		panic(err)
	}
}

// --- Timelock & M-of-N Multisig Queue ---

func SetTimelockConfig(cur realm, minDelaySec, gracePeriodSec int64, threshold int) {
	if err := mustGuard().SetTimelockConfig(0, cur, minDelaySec, gracePeriodSec, threshold); err != nil {
		panic(err)
	}
}

func Propose(cur realm, target, action, payload string, delaySec int64) uint64 {
	id, err := mustGuard().Propose(0, cur, target, action, payload, delaySec)
	if err != nil {
		panic(err)
	}
	return id
}

func Approve(cur realm, opID uint64) {
	if err := mustGuard().Approve(0, cur, opID); err != nil {
		panic(err)
	}
}

func Cancel(cur realm, opID uint64, reason string) {
	if err := mustGuard().Cancel(0, cur, opID, reason); err != nil {
		panic(err)
	}
}

func Execute(cur realm, opID uint64) string {
	op, err := mustGuard().MarkExecuted(0, cur, opID)
	if err != nil {
		panic(err)
	}
	return op.Target + ":" + op.Action
}

// --- Protected Realms Registry ---

func RegisterRealm(cur realm, pkgPath, label, description string) {
	g := mustGuard()
	if err := g.CheckAndConsume("registry", 1); err != nil {
		panic(err)
	}
	pkgPath = strings.TrimSpace(pkgPath)
	label = strings.TrimSpace(label)
	if pkgPath == "" || !strings.HasPrefix(pkgPath, "gno.land/") {
		panic("bastionhub: pkgPath must start with gno.land/")
	}
	if label == "" {
		panic("bastionhub: label must be non-empty")
	}
	caller := cur.Previous().Address()
	entry := &ProtectedRealm{
		PkgPath:      pkgPath,
		Label:        label,
		Description:  strings.TrimSpace(description),
		RegisteredBy: caller,
		RegisteredAt: time.Now().Unix(),
	}
	registry.Set(pkgPath, entry)
	chain.Emit(
		"BastionRealmRegistered",
		"pkg_path", pkgPath,
		"label", label,
		"by", caller.String(),
	)
}

// Read-only helpers for vm/qeval
func HasRole(role string, account address) bool {
	if guard == nil {
		return false
	}
	return guard.HasRole(role, account)
}

func IsPaused() bool {
	if guard == nil {
		return false
	}
	return guard.IsPaused()
}

func OperationCount() int {
	if guard == nil {
		return 0
	}
	return guard.OperationCount()
}

func RegistryCount() int {
	return registry.Size()
}
