package coo

import (
	"chain/runtime"

	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/linkkey/v0"
	"gno.land/r/nym-pigeon999/rc0/coo/access"
)

// ClaimMessage is the exact byte string a link key signs to claim a gift:
//
//	coo:claim:v1|<chainId>|<realmPath>|<campaignId>|<recipient>|<keeper>
func ClaimMessage(campaignID uint64, recipient, keeper address) string {
	return linkkey.ClaimMessage(runtime.ChainID(), realmPath, campaignID, recipient, keeper)
}

// Read-only views. Scalars are plain return values; records are JSON (see json.gno).

// Admin returns the platform admin (from the access realm).
func Admin() address {
	return access.Admin()
}

// CanCreate reports whether account may create campaigns.
func CanCreate(account address) bool {
	return canCreate(account)
}

// IsKeeper reports whether account holds the keeper role.
func IsKeeper(account address) bool {
	return isKeeper(account)
}

// KeeperURL is a keeper's API endpoint ("" when unlisted or no longer a keeper).
func KeeperURL(account address) string {
	record := keeperOf(account)
	if record == nil || !isKeeper(account) {
		return ""
	}

	return record.url
}

// HasClaimed reports whether account already claimed from a shared campaign.
func HasClaimed(campaignID uint64, account address) bool {
	target := store.Campaigns().Get(campaignID)

	return target != nil && store.HasClaimed(target, account)
}

// IsSolvent reports whether the realm holds at least the GNOT (ugnot) gifts reserved for open campaigns.
// Only ugnot is checked: a GRC20 issuer can move this realm's balance of its own token,
// which would otherwise turn this signal false for every asset.
// ReservesJSON reports each asset, tokens included.
func IsSolvent() bool {
	return coversReserve(Denom, store.Reserves().Of(Denom))
}

// LinkCard returns a link's message card while it is stored,
// until the link is claimed or revoked (a shared link keeps its card), else "".
func LinkCard(campaignID uint64, publicKey string) string {
	target, link := lookupLink(campaignID, publicKey)
	if link == nil {
		return ""
	}

	return store.Card(target, link)
}

// lookupLink returns a campaign and one of its links.
// The link is nil when either is missing or the key is malformed.
func lookupLink(campaignID uint64, publicKey string) (*campaign.Campaign, *campaign.Link) {
	target := store.Campaigns().Get(campaignID)
	if target == nil {
		return nil, nil
	}

	normalized, err := linkkey.NormalizePublicKey(publicKey)
	if err != nil {
		return target, nil
	}

	return target, store.Link(target, normalized)
}
