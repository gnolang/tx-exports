package coo

import (
	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
)

// maxKeeperURLLength bounds a keeper's API URL.
const maxKeeperURLLength = 256

// RegisterKeeper lists (or updates the URL of) a keeper:
// an account that submits claims for recipients and may gatekeep shared campaigns.
// The account must first hold the keeper role in the access realm
// (access.GrantRole(access.RoleKeeper, account)).
// url is its API endpoint (http(s)://…, "" to keep it unlisted). Admin or governance.
func RegisterKeeper(cur realm, account address, url string) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateAddress(account, "keeper"))

	if account == Address() {
		fault.Fail(fault.CodeInvalidArgument, "the coo realm cannot be a keeper")
	}

	if !isKeeper(account) {
		fault.Fail(fault.CodeNotFound, "grant the keeper role in the access realm first")
	}

	must(validateKeeperURL(url))

	record := &keeperRecord{url: url, registeredAt: blockTime()}
	if previous := keeperOf(account); previous != nil {
		record.registeredAt = previous.registeredAt
	}

	keepers.Set(account.String(), record)
	emitKeeperChanged(EventKeeperRegistered, account, url)
}

// UnregisterKeeper removes a keeper's listing.
// It does not revoke the keeper role: do that in the access realm (access.RevokeRole),
// which alone stops the account from gatekeeping. Admin or governance.
func UnregisterKeeper(cur realm, account address) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateAddress(account, "keeper"))

	if _, removed := keepers.Remove(account.String()); !removed {
		fault.Fail(fault.CodeNotFound, "not a listed keeper")
	}

	emitKeeperChanged(EventKeeperUnregistered, account, "")
}
