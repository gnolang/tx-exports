package coo

import (
	"chain/banker"
	"strconv"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Platform admin and governance are both read from the access realm,
// which also moves the admin seat and sets governance.
// They cannot touch campaign funds.
//
// Admin or governance: gate who may create campaigns (allowlist, or open creation),
// list keeper URLs, set the service fees and the message card size,
// and halt the realm in an emergency.
// During a halt, claims, link registration, top-ups and new campaigns stop;
// Close, Purge, RevokeLink, Extend, SetPaused and SetGatekeeper keep working.
//
// Admin only, because they move funds: set where fees go (SetFeeCollector)
// and sweep what the realm holds beyond the gift reserves (Sweep).

// AddCreator allows account to create campaigns. Admin or governance.
func AddCreator(cur realm, account address) {
	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateAddress(account, "creator"))

	creators.Set(account.String(), true)
	emitCreatorChanged(EventCreatorAdded, account)
}

// RemoveCreator revokes account's permission to create campaigns.
// Existing campaigns are unaffected. Admin or governance.
func RemoveCreator(cur realm, account address) {
	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateAddress(account, "creator"))

	if _, removed := creators.Remove(account.String()); !removed {
		fault.Fail(fault.CodeNotFound, "not a creator")
	}

	emitCreatorChanged(EventCreatorRemoved, account)
}

// SetOpenCreation lets anyone create campaigns (true, the default)
// or only allowlisted creators (false). Admin or governance.
func SetOpenCreation(cur realm, open bool) {
	caller := cur.Previous().Address()
	assertAuthority(caller)

	config.openCreation = open

	emitConfigChanged()
}

// SetFees sets the service fees in ugnot: perCampaign per created campaign
// and perLink per gift (MaxClaims, also on TopUp).
// Both default to 0 and go to the fee collector. Admin or governance.
func SetFees(cur realm, perCampaign, perLink int64) {
	caller := cur.Previous().Address()
	assertAuthority(caller)

	fees := campaign.Fees{PerCampaign: perCampaign, PerLink: perLink}
	must(fees.Validate())

	config.fees = fees

	emitConfigChanged()
}

// SetFeeCollector sets where service fees go (default: the Coo treasury realm).
// Admin only (not governance): it moves future fees.
func SetFeeCollector(cur realm, collector address) {
	caller := cur.Previous().Address()
	assertAdmin(caller)
	must(campaign.ValidateAddress(collector, "fee collector"))

	if collector == Address() {
		fault.Fail(fault.CodeInvalidArgument, "fees cannot go to the coo realm itself")
	}

	config.feeCollector = collector

	emitConfigChanged()
}

// SetCardLength sets the message card size (chars) of campaigns created from now on;
// 0 disables cards.
// Every link stores one card, so this sets the creator's storage deposit per link
// (about 100 ugnot per char at the default storage price).
// Admin or governance.
func SetCardLength(cur realm, length int) {
	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateCardLength(length))

	config.cardLength = length

	emitConfigChanged()
}

// SetClaimFee sets the ugnot campaigns created from now on pay per claim
// to the keeper that submits it (0..campaign.MaxClaimFee).
// Existing campaigns keep the fee they were created with.
// Admin or governance.
func SetClaimFee(cur realm, fee int64) {
	caller := cur.Previous().Address()
	assertAuthority(caller)
	must(campaign.ValidateClaimFee(fee))

	config.claimFee = fee

	emitConfigChanged()
}

// MaxSharedClaimsPerHour bounds SetSharedClaimsPerHour.
const MaxSharedClaimsPerHour = campaign.MaxLinksPerCampaign

// SetSharedClaimsPerHour sets how many claims one shared campaign takes per hour (1..MaxSharedClaimsPerHour).
// It applies to every shared campaign at once.
// It bounds what a compromised gatekeeper can pay out before the creator reacts.
// Admin or governance.
func SetSharedClaimsPerHour(cur realm, limit int64) {
	caller := cur.Previous().Address()
	assertAuthority(caller)

	if limit < 1 || limit > MaxSharedClaimsPerHour {
		fault.Fail(fault.CodeInvalidArgument, "shared claims per hour must be 1.."+
			strconv.FormatInt(MaxSharedClaimsPerHour, 10))
	}

	config.sharedClaimsPerHour = limit

	emitConfigChanged()
}

// SetHalted stops (true) or resumes (false) claims, link registration,
// top-ups and campaign creation.
// Close, Purge, RevokeLink, Extend, SetPaused, SetGatekeeper and Sweep keep working,
// so creators can always recover their funds and keep their campaigns from expiring.
// Admin or governance.
func SetHalted(cur realm, halted bool) {
	caller := cur.Previous().Address()
	assertAuthority(caller)

	config.halted = halted

	emitConfigChanged()
}

// Sweep sends amount of asset that the realm holds beyond its gift reserves to `to`:
// coins sent to the realm directly, or tokens a token issuer credited to it.
// amount <= 0 sweeps all of it.
// Campaign gifts are out of reach: the reserve of asset stays covered.
// It works while halted. Admin only (not governance). Returns the amount swept.
func Sweep(cur realm, asset string, to address, amount int64) int64 {
	caller := cur.Previous().Address()
	assertAdmin(caller)
	must(campaign.ValidateAddress(to, "recipient"))

	if to == Address() {
		fault.Fail(fault.CodeInvalidArgument, "cannot sweep to the coo realm itself")
	}

	gift := mustAsset(asset)

	surplus := surplusOf(asset, gift)
	if surplus <= 0 {
		fault.Fail(fault.CodeInactive, "nothing to sweep: the balance of "+asset+" does not exceed its reserve")
	}

	if amount <= 0 {
		amount = surplus
	}

	if amount > surplus {
		fault.Fail(fault.CodeInvalidArgument, "amount exceeds the sweepable "+strconv.FormatInt(surplus, 10))
	}

	if pay, ok := payoutOf(gift, to, amount); ok {
		if pay.token == "" {
			banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
		} else {
			grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
		}
	}
	emitSwept(asset, to, amount, caller)

	return amount
}
