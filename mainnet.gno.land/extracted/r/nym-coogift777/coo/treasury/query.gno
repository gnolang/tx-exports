package treasury

import "chain/banker"

// Balance is the treasury's ugnot balance.
func Balance() int64 {
	return banker.NewReadonlyBanker().GetCoin(Address(), Denom)
}
