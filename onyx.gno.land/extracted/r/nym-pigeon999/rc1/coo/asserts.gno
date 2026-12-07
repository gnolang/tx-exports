package coo

import (
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/linkkey/v0"
	"gno.land/r/nym-pigeon999/rc1/coo/access"
)

// mustAsset resolves an asset key or fails with invalid_argument.
func mustAsset(key string) giftAsset {
	must(campaign.ValidateAssetKey(key))

	gift := assetOf(key)
	if gift == nil {
		fault.Fail(fault.CodeInvalidArgument, "unknown GRC20 token "+strconv.Quote(key))
	}

	return gift
}

// must panics with err in the realm format ("coo: <code>: <detail>").
func must(err error) {
	if err == nil {
		return
	}

	fault.Panic(err)
}

// assertAuthority fails unless caller is the admin or the governance account of the access realm.
func assertAuthority(caller address) {
	if !access.IsAuthority(caller) {
		fault.Fail(fault.CodeUnauthorized, "admin or governance only")
	}
}

// assertAdmin fails unless caller is the admin of the access realm.
// Actions that move funds (Sweep, SetFeeCollector) use it,
// so a leaked governance key cannot take money.
func assertAdmin(caller address) {
	if !access.IsAdmin(caller) {
		fault.Fail(fault.CodeUnauthorized, "admin only")
	}
}

// assertCardLength fails unless expected is the card size new campaigns get now.
func assertCardLength(expected int) {
	if expected != config.cardLength {
		fault.Fail(fault.CodeInvalidArgument, "card length changed: the realm now uses "+
			strconv.Itoa(config.cardLength)+" chars per card, not "+strconv.Itoa(expected))
	}
}

// assertClaimFee fails unless expected is the claim fee new campaigns get now.
func assertClaimFee(expected int64) {
	if expected != config.claimFee {
		fault.Fail(fault.CodeInvalidArgument, "claim fee changed: the realm now takes "+
			strconv.FormatInt(config.claimFee, 10)+Denom+" per claim, not "+strconv.FormatInt(expected, 10))
	}
}

// assertNotHalted fails while the admin has halted the realm.
func assertNotHalted() {
	if config.halted {
		fault.Fail(fault.CodeHalted, "coo is halted by the admin")
	}
}

// mustCampaign loads a campaign or fails with not_found.
func mustCampaign(campaignID uint64) *campaign.Campaign {
	found := store.Campaigns().Get(campaignID)
	if found == nil {
		fault.Fail(fault.CodeNotFound, "campaign "+strconv.FormatUint(campaignID, 10))
	}

	return found
}

// mustOwnedCampaign loads a campaign that caller created.
// action names the refused action in the error.
func mustOwnedCampaign(caller address, campaignID uint64, action string) *campaign.Campaign {
	owned := mustCampaign(campaignID)
	must(owned.CheckCreator(caller, action))

	return owned
}

// mustLink loads a registered link of target by (unnormalized) public key.
func mustLink(target *campaign.Campaign, publicKey string) *campaign.Link {
	normalized, err := linkkey.NormalizePublicKey(publicKey)
	must(err)

	link := store.Link(target, normalized)
	if link == nil {
		fault.Fail(fault.CodeNotFound, "link is not registered for this campaign")
	}

	return link
}

// validateKeeperURL accepts "" or a printable http(s) URL without spaces or quotes.
func validateKeeperURL(url string) error {
	if url == "" {
		return nil
	}

	if len(url) > maxKeeperURLLength {
		return fault.InvalidArgument("keeper url must be at most " + strconv.Itoa(maxKeeperURLLength) + " chars")
	}

	if !strings.HasPrefix(url, "https://") && !strings.HasPrefix(url, "http://") {
		return fault.InvalidArgument("keeper url must start with https:// or http://")
	}

	for index := 0; index < len(url); index++ {
		character := url[index]
		if character <= ' ' || character >= 0x7f || character == '"' || character == '\\' {
			return fault.InvalidArgument("keeper url must be printable ASCII without spaces or quotes")
		}
	}

	return nil
}
