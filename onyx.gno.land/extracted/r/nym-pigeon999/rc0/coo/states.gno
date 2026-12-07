package coo

import (
	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
	storage "gno.land/p/nym-pigeon999/rc0/coo/v0"
	"gno.land/p/nt/bptree/v0"
	"gno.land/r/nym-pigeon999/rc0/coo/access"
)

// surplusOf is the realm's balance of asset beyond its reserve;
// negative when the reserve is not covered.
func surplusOf(asset string, gift giftAsset) int64 {
	return gift.BalanceOf(Address()) - store.Reserves().Of(asset)
}

// payableRefund is what the realm can pay back of reserve.
// A token that left the registry pays nothing, and a token issuer can move this realm's balance away:
// the campaign still closes, refunding what is there.
func payableRefund(gift giftAsset, reserve int64) int64 {
	if gift == nil {
		return 0
	}

	if gift.IsNative() {
		return reserve
	}

	balance := gift.BalanceOf(Address())
	if balance < 0 {
		return 0
	}

	if balance < reserve {
		return balance
	}

	return reserve
}

// Denom is the native coin.
const Denom = campaign.NativeDenom

// settings are the parameters set by the admin or governance.
type settings struct {
	halted       bool
	openCreation bool
	fees         campaign.Fees // service fees, paid to feeCollector
	cardLength   int           // message card size of new campaigns
	feeCollector address
}

var (
	// realmPath and self are this realm's package path and address, read from its own frame at init.
	// The path is part of the signed claim message,
	// so a signature can never be replayed against another deployment.
	realmPath string
	self      address

	config   *settings
	creators *bptree.BPTree // address -> true: the creator allowlist
	keepers  *bptree.BPTree // address -> *keeperRecord: listed keeper URLs
	store    *storage.Store
)

// isAllowlisted reports whether account may create campaigns while creation is not open.
func isAllowlisted(account address) bool {
	return account != "" && (access.IsAuthority(account) || creators.Has(account.String()))
}

// canCreate reports whether account may create campaigns.
func canCreate(account address) bool {
	return account != "" && (config.openCreation || isAllowlisted(account))
}

// keeperRecord is the public listing of a keeper.
type keeperRecord struct {
	url          string // its API endpoint ("" if private)
	registeredAt int64
}

// isKeeper reports whether account holds the keeper role in the access realm.
// Only that role matters for claims and gatekeeping; the listing below is informational.
func isKeeper(account address) bool {
	return account != "" && access.HasRole(access.RoleKeeper, account)
}

// keeperOf returns the listing of a keeper, or nil.
func keeperOf(account address) *keeperRecord {
	value := keepers.Get(account.String())
	if value == nil {
		return nil
	}

	record, ok := value.(*keeperRecord)
	fault.Invariant(ok, "corrupt keeper record")

	return record
}

// coversReserve reports whether the realm's balance of asset covers reserve.
// An asset that is not registered covers nothing.
func coversReserve(asset string, reserve int64) bool {
	gift := assetOf(asset)
	if gift == nil {
		return false
	}

	return gift.BalanceOf(Address()) >= reserve
}
