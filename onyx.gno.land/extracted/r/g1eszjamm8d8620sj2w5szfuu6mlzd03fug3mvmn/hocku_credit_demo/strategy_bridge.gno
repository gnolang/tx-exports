package hocku_credit_demo

// The checked-in bridge cannot deploy or redeem funds. A verified release
// must wire these internal functions to one pinned adapter package.
func adapterIdentity() adapterBinding {
	return adapterBinding{}
}

func adapterOwner(_ string) address {
	return ""
}

func adapterDeposit(_ realm, _ address, _, _ int64) depositResult {
	panic("strategy_unavailable")
}

func adapterQuoteNet(_ string) (int64, string, bool) {
	return 0, nativeDenom, false
}

func adapterRedeemPartial(_ realm, _ address, _ string, _, _ int64) redemptionResult {
	panic("strategy_unavailable")
}

func adapterRedeemAll(_ realm, _ address, _ string, _ int64) redemptionResult {
	panic("strategy_unavailable")
}
