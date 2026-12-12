// Heirs: the registry of who gets what. Shares are fixed at registration and
// frozen the moment the vault leaves the healthy state, so no heir can be
// added after the fact to front-run a claim ??? and no owner can rewrite the
// split once guardians are involved.
package vault2

import "time"

// AddHeir registers heir with share basis points (ShareTotal = 100%).
// Heirs may only be edited while the vault is healthy.
func AddHeir(cur realm, id int, heir address, share int64) {
	v := mustOwnedVault(cur, id)

	require(v.Status(time.Now()) == StatePing, "heirs can only be edited while the vault is healthy")
	require(heir.IsValid(), "invalid heir address")
	require(heir != v.owner, "the owner cannot be their own heir")
	require(share > 0, "share must be positive")
	require(share <= ShareTotal, "share exceeds the whole vault")
	require(!v.heirs.Has(string(heir)), "heir already registered")
	require(v.shareSum()+share <= ShareTotal, "heir shares would exceed 100%")

	v.heirs.Set(string(heir), &Heir{addr: heir, share: share})
}

// RemoveHeir unregisters an heir, releasing their share. Only while healthy.
func RemoveHeir(cur realm, id int, heir address) {
	v := mustOwnedVault(cur, id)

	require(v.Status(time.Now()) == StatePing, "heirs can only be edited while the vault is healthy")
	removed, ok := v.heirs.Remove(string(heir))
	require(ok, "heir not registered")
	require(!removed.(*Heir).claimed, "a claimed share cannot be released")
}

// shareSum is the total of all registered shares, in basis points.
func (v *Vault) shareSum() int64 {
	var total int64
	v.heirs.Iterate("", "", func(_ string, val any) bool {
		total += val.(*Heir).share
		return false
	})
	return total
}

// ShareOf reports an heir's registered share, or 0 for a non-heir.
func ShareOf(id int, heir address) int64 {
	v := mustVault(id)
	raw := v.heirs.Get(string(heir))
	if raw == nil {
		return 0
	}
	return raw.(*Heir).share
}

// IsHeir reports whether addr is a registered heir of vault id.
func IsHeir(id int, heir address) bool {
	v := mustVault(id)
	return v.heirs.Has(string(heir))
}
