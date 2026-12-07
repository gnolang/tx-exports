package coo

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/linkkey/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Machine-readable views are JSON because the keeper and the web app read them with vm/qeval,
// which only returns printable values.
// Integers are JSON strings: int64 does not fit a JavaScript number.
//
// The encoders are plain functions, not a builder type:
// every type declared in a realm is loaded on each of its transactions,
// while a function is only loaded when it runs, and these only run in queries.

// jsonObject joins encoded fields (see jsonString and friends) into an object.
func jsonObject(fields ...string) string {
	return "{" + strings.Join(fields, ",") + "}"
}

// jsonArray joins encoded values into an array.
func jsonArray(values []string) string {
	return "[" + strings.Join(values, ",") + "]"
}

// jsonString encodes a string field.
func jsonString(name, value string) string {
	return quoteJSON(name) + ":" + quoteJSON(value)
}

// jsonInt encodes an integer field as a string.
func jsonInt(name string, value int64) string {
	return jsonString(name, strconv.FormatInt(value, 10))
}

// jsonUint encodes an unsigned integer field as a string.
func jsonUint(name string, value uint64) string {
	return jsonString(name, strconv.FormatUint(value, 10))
}

// jsonBool encodes a boolean field.
func jsonBool(name string, value bool) string {
	return quoteJSON(name) + ":" + strconv.FormatBool(value)
}

// jsonNumber encodes a small integer field as a JSON number.
func jsonNumber(name string, value int) string {
	return quoteJSON(name) + ":" + strconv.Itoa(value)
}

// quoteJSON encodes text as a JSON string literal.
// Control characters, U+2028 and U+2029 are escaped,
// so the result is also a valid JavaScript string literal.
// <, > and & are not escaped: it is not safe to embed in HTML as is
// (no Coo output is rendered as HTML).
func quoteJSON(text string) string {
	var builder strings.Builder

	builder.WriteByte('"')

	for _, character := range text {
		switch {
		case character == '"':
			builder.WriteString(`\"`)
		case character == '\\':
			builder.WriteString(`\\`)
		case character < ' ' || character == 0x7f || character == 0x2028 || character == 0x2029:
			escaped := strconv.FormatInt(int64(character), 16)
			builder.WriteString(`\u` + strings.Repeat("0", 4-len(escaped)) + escaped)
		default:
			builder.WriteRune(character)
		}
	}

	builder.WriteByte('"')

	return builder.String()
}

// ReservesJSON pages through the assets that have gifts reserved for open campaigns, in asset order:
// the reserve, the realm's balance (0 for an asset no longer registered),
// and whether the balance covers the reserve.
// Pass the last returned asset as after ("" for the first page).
func ReservesJSON(after string, limit int) string {
	limit = pageSize(limit)

	var reserves []string

	store.Reserves().IterateAfter(after, func(asset string, reserve int64) bool {
		balance := int64(0)
		if gift := assetOf(asset); gift != nil {
			balance = gift.BalanceOf(Address())
		}

		reserves = append(reserves, jsonObject(
			jsonString("asset", asset),
			jsonInt("reserve", reserve),
			jsonInt("balance", balance),
			jsonBool("solvent", balance >= reserve),
		))

		return len(reserves) >= limit
	})

	return jsonArray(reserves)
}

// KeepersJSON pages through the listed keepers in address order:
// address, API url, listing time and whether the account still holds the keeper role
// (a revoked keeper cannot gatekeep or relay claims).
// Pass the last returned address as after ("" for the first page).
func KeepersJSON(after address, limit int) string {
	limit = pageSize(limit)

	var listed []string

	keepers.Iterate(after.String(), "", func(key string, value any) bool {
		if key == after.String() {
			return false
		}

		record, ok := value.(*keeperRecord)
		fault.Invariant(ok, "corrupt keeper record")

		listed = append(listed, jsonObject(
			jsonString("address", key),
			jsonString("url", record.url),
			jsonInt("registeredAt", record.registeredAt),
			jsonBool("active", isKeeper(address(key))),
		))

		return len(listed) >= limit
	})

	return jsonArray(listed)
}

// ConfigJSON returns the realm configuration.
func ConfigJSON() string {
	return jsonObject(
		jsonString("realm", realmPath),
		jsonString("address", Address().String()),
		jsonString("chainId", runtime.ChainID()),
		jsonString("denom", Denom),
		jsonBool("halted", config.halted),
		jsonBool("openCreation", config.openCreation),
		jsonInt("campaignFee", config.fees.PerCampaign),
		jsonInt("linkFee", config.fees.PerLink),
		jsonInt("cardLen", int64(config.cardLength)),
		jsonInt("claimFee", config.claimFee),
		jsonInt("sharedClaimsPerHour", config.sharedClaimsPerHour),
		jsonString("feeCollector", config.feeCollector.String()),
		jsonUint("campaigns", store.Campaigns().Count()),
		jsonInt("maxLinksPerCall", campaign.MaxLinksPerCall),
		jsonInt("maxLinksPerCampaign", campaign.MaxLinksPerCampaign),
		jsonInt("now", blockTime()),
	)
}

// TokenInfoJSON describes a GRC20 gift token for clients, as its registry reports it:
// name, symbol, decimals and, for owner, the balance and the allowance granted to this realm.
// It returns "" for the native coin (clients know it) and for unknown tokens.
func TokenInfoJSON(asset string, owner address) string {
	if asset == Denom || campaign.ValidateAssetKey(asset) != nil {
		return ""
	}

	token := grc20reg.Get(asset)
	if token == nil {
		return ""
	}

	return jsonObject(
		jsonString("asset", asset),
		jsonString("name", token.GetName()),
		jsonString("symbol", token.GetSymbol()),
		jsonNumber("decimals", token.GetDecimals()),
		jsonInt("balance", token.BalanceOf(owner)),
		jsonInt("allowance", token.Allowance(owner, Address())),
	)
}

// CampaignJSON returns one campaign ("" if it does not exist).
func CampaignJSON(campaignID uint64) string {
	target := store.Campaigns().Get(campaignID)
	if target == nil {
		return ""
	}

	return campaignJSON(target, blockTime())
}

// CampaignsByCreatorJSON returns up to limit of creator's campaigns
// with an id below beforeID (0: from the newest), newest first.
// Pass the last returned id as beforeID for the next page.
func CampaignsByCreatorJSON(creator address, beforeID uint64, limit int) string {
	now := blockTime()

	var campaigns []string

	store.Campaigns().IterateByCreator(creator, beforeID, limit, func(created *campaign.Campaign) bool {
		campaigns = append(campaigns, campaignJSON(created, now))

		return false
	})

	return jsonArray(campaigns)
}

// LinkJSON returns one link of a campaign
// ("" if it is not registered or the campaign's link storage was deleted on close).
func LinkJSON(campaignID uint64, publicKey string) string {
	target, link := lookupLink(campaignID, publicKey)
	if link == nil {
		return ""
	}

	return linkJSON(link, target.IsShared())
}

// LinksJSON pages through a campaign's links, ordered by public key.
// Pass the last returned public key as after ("" for the first page).
func LinksJSON(campaignID uint64, after string, limit int) string {
	var links []string

	target := store.Campaigns().Get(campaignID)
	if target == nil {
		return jsonArray(links)
	}

	start := after
	if start != "" {
		normalized, err := linkkey.NormalizePublicKey(after)
		if err != nil {
			return jsonArray(links)
		}

		start = normalized
	}

	limit = pageSize(limit)

	store.IterateLinks(target, start, func(link *campaign.Link) bool {
		links = append(links, linkJSON(link, target.IsShared()))

		return len(links) >= limit
	})

	return jsonArray(links)
}

func campaignJSON(target *campaign.Campaign, now int64) string {
	return jsonObject(
		jsonUint("id", target.ID),
		jsonString("creator", target.Creator.String()),
		jsonString("title", target.Title),
		jsonString("asset", target.Asset),
		jsonString("mode", target.Mode.String()),
		jsonString("options", target.Options),
		jsonString("gatekeeper", target.Gatekeeper.String()),
		jsonInt("pot", target.Pot),
		jsonInt("amountPerClaim", target.AmountPerClaim),
		jsonInt("maxClaims", target.MaxClaims),
		jsonInt("linkCount", target.LinkCount),
		jsonInt("revoked", target.RevokedCount),
		jsonInt("claimed", target.ClaimedCount),
		jsonInt("claimedAmount", target.ClaimedAmount),
		jsonInt("giftReserve", target.GiftReserve),
		jsonInt("refundedGift", target.RefundedGift),
		jsonInt("claimFee", target.ClaimFee),
		jsonInt("feeReserve", target.FeeReserve),
		jsonInt("refundedFee", target.RefundedFee),
		jsonInt("windowStart", target.WindowStart),
		jsonInt("windowClaims", target.WindowClaims),
		jsonInt("cardLen", int64(target.CardLength)),
		jsonInt("createdAt", target.CreatedAt),
		jsonInt("claimEnd", target.ClaimEnd),
		jsonInt("closedAt", target.ClosedAt),
		jsonBool("paused", target.Paused),
		jsonBool("closed", target.Closed),
		jsonBool("purged", target.Purged),
		jsonString("status", target.Status(now).String()),
	)
}

func linkJSON(link *campaign.Link, shared bool) string {
	return jsonObject(
		jsonString("pubKey", link.PublicKey),
		jsonInt("amount", link.Amount),
		jsonString("sealed", link.Seal),
		jsonBool("claimed", link.Claimed),
		jsonBool("revoked", link.Revoked),
		jsonBool("shared", shared),
		jsonString("recipient", link.Recipient.String()),
		jsonString("keeper", link.Keeper.String()),
		jsonInt("claimedAt", link.ClaimedAt),
	)
}
