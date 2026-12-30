package imara

import "chain/banker"

// Native bank transfers can arrive without invoking any realm function. The
// dust view includes these unsolicited transfers; they never become user credit.
func NativeCustody() (bank, assigned, dust uint64) {
	bank = uint64(banker.NewReadonlyBanker().GetCoin(realmAddress, "ugnot"))
	assigned = add(add(add(add(totalCollateral, spCollateral), totalSurplus), unallocatedRedemptionFees), treasuryGNOT)
	if bank < assigned {
		return bank, assigned, 0
	}
	return bank, assigned, bank - assigned
}
