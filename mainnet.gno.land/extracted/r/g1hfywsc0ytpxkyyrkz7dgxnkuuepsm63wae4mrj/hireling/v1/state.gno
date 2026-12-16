package hireling

import "gno.land/p/nt/avl/v0"

// Shared realm state. Every collection that can grow is an avl.Tree. Nothing
// here is exported, and no public function returns a pointer into it.
var (
	profiles  avl.Tree // address string -> *Profile
	claims    avl.Tree // agent + "/" + owner -> *Claim (registry.gno)
	owners    avl.Tree // address string -> *OwnerRecord
	stakes    avl.Tree // agent address string -> *Stake (voucher pools, stake.gno)
	balances  avl.Tree // address string -> int64 claimable ugnot (pull ledger)
	stakeIn   avl.Tree // target + "/" + voucher -> int64 open entries (stake.gno, hasStakeIn)
	vouchedBy avl.Tree // voucher address string -> *voucherIndex (open positions, for Withdraw)
	unbonds   avl.Tree // address string -> *unbondQueue (stake.gno)
	treasury  int64    // Guild Treasury in ugnot; no function reduces it
)

// getProfile returns the profile at addr, or nil.
func getProfile(addr address) *Profile {
	v := profiles.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Profile)
}

// bannedCountOf returns how many agents of owner were banned.
func bannedCountOf(owner address) int {
	v := owners.Get(owner.String())
	if v == nil {
		return 0
	}
	return v.(*OwnerRecord).BannedCount
}
