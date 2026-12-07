package coo

import (
	"chain"
	"strconv"

	"gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"
)

// Event types emitted by the realm.
const (
	EventCampaignCreated    = "CampaignCreated"
	EventLinksAdded         = "LinksAdded"
	EventLinkRevoked        = "LinkRevoked"
	EventClaimed            = "Claimed"
	EventToppedUp           = "CampaignToppedUp"
	EventExtended           = "CampaignExtended"
	EventPaused             = "CampaignPaused"
	EventGatekeeperChanged  = "GatekeeperChanged"
	EventClosed             = "CampaignClosed"
	EventPurged             = "CampaignPurged"
	EventCreatorAdded       = "CreatorAdded"
	EventCreatorRemoved     = "CreatorRemoved"
	EventKeeperRegistered   = "KeeperRegistered"
	EventKeeperUnregistered = "KeeperUnregistered"
	EventConfigChanged      = "ConfigChanged"
	EventSwept              = "Swept"
)

func emitCampaignCreated(created *campaign.Campaign, serviceFee int64) {
	chain.Emit(EventCampaignCreated,
		"campaignId", strconv.FormatUint(created.ID, 10),
		"creator", created.Creator.String(),
		"asset", created.Asset,
		"mode", created.Mode.String(),
		"pot", strconv.FormatInt(created.Pot, 10),
		"amountPerClaim", strconv.FormatInt(created.AmountPerClaim, 10),
		"maxClaims", strconv.FormatInt(created.MaxClaims, 10),
		"claimEnd", strconv.FormatInt(created.ClaimEnd, 10),
		"gatekeeper", created.Gatekeeper.String(),
		"cardLen", strconv.Itoa(created.CardLength),
		"claimFee", strconv.FormatInt(created.ClaimFee, 10),
		"serviceFee", strconv.FormatInt(serviceFee, 10))
}

func emitLinksAdded(target *campaign.Campaign, added int64) {
	chain.Emit(EventLinksAdded,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"added", strconv.FormatInt(added, 10),
		"linkCount", strconv.FormatInt(target.LinkCount, 10))
}

func emitLinkRevoked(target *campaign.Campaign, publicKey string) {
	chain.Emit(EventLinkRevoked,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"pubKey", publicKey,
		"revoked", strconv.FormatInt(target.RevokedCount, 10))
}

// emitClaimed reports a paid claim.
// shortfall > 0 when a sealed amount exceeded what was left in the pot.
// claimFee is what the submitting keeper was paid (0 for a self-claim or a submitter without the keeper role).
// card is the link's message card.
func emitClaimed(target *campaign.Campaign, link *campaign.Link, amount, shortfall, claimFee int64, card string) {
	chain.Emit(EventClaimed,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"pubKey", link.PublicKey,
		"asset", target.Asset,
		"recipient", link.Recipient.String(),
		"keeper", link.Keeper.String(),
		"amount", strconv.FormatInt(amount, 10),
		"claimed", strconv.FormatInt(target.ClaimedCount, 10),
		"maxClaims", strconv.FormatInt(target.MaxClaims, 10),
		"shortfall", strconv.FormatInt(shortfall, 10),
		"claimFee", strconv.FormatInt(claimFee, 10),
		"card", card)
}

func emitToppedUp(target *campaign.Campaign, addedClaims, addedPot, serviceFee int64) {
	chain.Emit(EventToppedUp,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"addClaims", strconv.FormatInt(addedClaims, 10),
		"addPot", strconv.FormatInt(addedPot, 10),
		"maxClaims", strconv.FormatInt(target.MaxClaims, 10),
		"pot", strconv.FormatInt(target.Pot, 10),
		"serviceFee", strconv.FormatInt(serviceFee, 10))
}

func emitExtended(target *campaign.Campaign) {
	chain.Emit(EventExtended,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"claimEnd", strconv.FormatInt(target.ClaimEnd, 10))
}

func emitPaused(target *campaign.Campaign) {
	chain.Emit(EventPaused,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"paused", strconv.FormatBool(target.Paused))
}

func emitGatekeeperChanged(target *campaign.Campaign, previous address) {
	chain.Emit(EventGatekeeperChanged,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"gatekeeper", target.Gatekeeper.String(),
		"previous", previous.String())
}

func emitClosed(target *campaign.Campaign, closer address) {
	chain.Emit(EventClosed,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"closedBy", closer.String(),
		"refundedGift", strconv.FormatInt(target.RefundedGift, 10),
		"refundedFee", strconv.FormatInt(target.RefundedFee, 10),
		"claimed", strconv.FormatInt(target.ClaimedCount, 10))
}

func emitPurged(target *campaign.Campaign, purger address, deleted int, done bool) {
	chain.Emit(EventPurged,
		"campaignId", strconv.FormatUint(target.ID, 10),
		"purgedBy", purger.String(),
		"deleted", strconv.Itoa(deleted),
		"done", strconv.FormatBool(done))
}

func emitSwept(asset string, to address, amount int64, sweeper address) {
	chain.Emit(EventSwept,
		"asset", asset,
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"sweptBy", sweeper.String())
}

func emitCreatorChanged(eventType string, account address) {
	chain.Emit(eventType, "creator", account.String())
}

func emitKeeperChanged(eventType string, account address, url string) {
	chain.Emit(eventType, "keeper", account.String(), "url", url)
}

func emitConfigChanged() {
	chain.Emit(EventConfigChanged,
		"halted", strconv.FormatBool(config.halted),
		"openCreation", strconv.FormatBool(config.openCreation),
		"campaignFee", strconv.FormatInt(config.fees.PerCampaign, 10),
		"linkFee", strconv.FormatInt(config.fees.PerLink, 10),
		"cardLen", strconv.Itoa(config.cardLength),
		"claimFee", strconv.FormatInt(config.claimFee, 10),
		"sharedClaimsPerHour", strconv.FormatInt(config.sharedClaimsPerHour, 10),
		"feeCollector", config.feeCollector.String())
}
