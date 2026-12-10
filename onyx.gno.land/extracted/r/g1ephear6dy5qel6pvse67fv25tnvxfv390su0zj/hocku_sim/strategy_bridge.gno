package hocku_sim

import fixture "gno.land/r/g1ephear6dy5qel6pvse67fv25tnvxfv390su0zj/hocku_fixture"

func adapterIdentity() adapterBinding {
	id, path, revision, asset := fixture.Identity()
	return adapterBinding{id: id, path: path, revision: revision, asset: asset}
}

func adapterOwner(reference string) address {
	return fixture.Owner(reference)
}

func adapterDeposit(cur realm, owner address, maximum, minimum int64) depositResult {
	reference, basis, asset := fixture.Deposit(cross(cur), owner, maximum, minimum)
	return depositResult{reference: reference, basis: basis, asset: asset}
}

func adapterQuoteNet(reference string) (int64, string, bool) {
	return fixture.Net(reference)
}

func adapterRedeemPartial(cur realm, owner address, reference string, maximum, minimum int64) redemptionResult {
	ref, amount, asset := fixture.Redeem(cross(cur), owner, reference, maximum, minimum, false)
	return redemptionResult{reference: ref, received: amount, asset: asset}
}

func adapterRedeemAll(cur realm, owner address, reference string, minimum int64) redemptionResult {
	ref, amount, asset := fixture.Redeem(cross(cur), owner, reference, 0, minimum, true)
	return redemptionResult{reference: ref, received: amount, asset: asset}
}
