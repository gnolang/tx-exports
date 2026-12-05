// Distribution is generated against one concrete GRC20 realm.
// A single realm cannot safely import an arbitrary token path at runtime.
// Duplicate claims are rejected. The owner cannot redirect another beneficiary's allocation.
package distribution

import "errors"

type Allocation struct {
	Beneficiary address
	Amount      int64
	Claimed     bool
}

func MarkClaimed(item *Allocation, caller address) (int64, error) {
	if item == nil {
		return 0, errors.New("missing allocation")
	}
	if caller != item.Beneficiary {
		return 0, errors.New("only the beneficiary can claim")
	}
	if item.Claimed {
		return 0, errors.New("allocation already claimed")
	}
	if item.Amount < 0 {
		return 0, errors.New("invalid amount")
	}
	item.Claimed = true
	return item.Amount, nil
}
