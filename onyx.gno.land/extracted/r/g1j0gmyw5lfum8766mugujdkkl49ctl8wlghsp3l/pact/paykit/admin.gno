// SPDX-License-Identifier: GPL-3.0-or-later

package paykit

import (
	"chain/runtime"

	"gno.land/p/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/policy"
)

// CreateRegistry opens a registry. The caller becomes admin.
// expiryBlocks 0 keeps receipts until pruned is impossible: they never expire.
// custody true holds coins in this realm until Withdraw. Otherwise PayRegistry
// forwards them to the receiver in the same transaction.
func CreateRegistry(cur realm, name string, custody bool, expiryBlocks int64) {
	if !validName(name) {
		panic("paykit: bad registry name")
	}
	if expiryBlocks < 0 {
		panic("paykit: bad expiry")
	}
	if _, exists := loadReg(name); exists {
		panic("paykit: registry exists")
	}
	admin := cur.Previous().Address()
	if !validAddr(admin) {
		panic("paykit: bad admin")
	}
	saveReg(Registry{
		Name:          name,
		Admin:         admin,
		Custody:       custody,
		ExpiryBlocks:  expiryBlocks,
		CreatedHeight: runtime.ChainHeight(),
		NextSeq:       1,
	})
}

// ProposeAdmin starts a two-step admin transfer.
func ProposeAdmin(cur realm, name string, next address) {
	reg := mustReg(name)
	requireAdmin(cur, reg)
	if !validAddr(next) || next == reg.Admin {
		panic("paykit: bad admin")
	}
	reg.PendingAdmin = next
	saveReg(reg)
}

// AcceptAdmin completes a transfer. The caller must be the pending admin.
func AcceptAdmin(cur realm, name string) {
	reg := mustReg(name)
	caller := cur.Previous().Address()
	if reg.PendingAdmin == address("") || caller != reg.PendingAdmin {
		panic("paykit: admin only")
	}
	reg.Admin = caller
	reg.PendingAdmin = address("")
	saveReg(reg)
}

// SetPaused blocks or unblocks PayRegistry. Withdraw is not paused.
func SetPaused(cur realm, name string, paused bool) {
	reg := mustReg(name)
	requireAdmin(cur, reg)
	reg.Paused = paused
	saveReg(reg)
}

// SetPolicy compiles specText and stores its canonical form.
// Only built-in policy ops are accepted.
func SetPolicy(cur realm, name, specText string) {
	reg := mustReg(name)
	requireAdmin(cur, reg)
	if len(specText) == 0 || len(specText) > policy.MaxSpecBytes {
		panic("paykit: bad spec")
	}
	spec, err := policy.Parse(specText)
	if err != nil {
		panic("paykit: " + err.Error())
	}
	if _, err := spec.Compile(); err != nil {
		panic("paykit: " + err.Error())
	}
	reg.SpecText = spec.Canonical()
	saveReg(reg)
}

// ClearPolicy removes the registry policy. The pause flag still applies.
func ClearPolicy(cur realm, name string) {
	reg := mustReg(name)
	requireAdmin(cur, reg)
	reg.SpecText = ""
	saveReg(reg)
}

// GetRegistry returns a copy of the registry.
func GetRegistry(name string) (Registry, bool) {
	return loadReg(name)
}

// PolicyText returns the canonical spec, or empty when no policy is set.
func PolicyText(name string) (string, bool) {
	reg, ok := loadReg(name)
	if !ok {
		return "", false
	}
	return reg.SpecText, true
}

// RegistryNames returns up to limit registry names in tree order.
func RegistryNames(limit int) []string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	out := make([]string, 0, limit)
	registries.Iterate("", "", func(key string, _ any) bool {
		if len(out) >= limit {
			return true
		}
		out = append(out, key)
		return false
	})
	return out
}
