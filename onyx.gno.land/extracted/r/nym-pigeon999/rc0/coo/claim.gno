package coo

import (
	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/linkkey/v0"
)

// Claim pays one gift of a campaign to recipient and returns the amount paid.
//
// publicKey identifies the link.
// signature is the link key's ed25519 signature (128 hex chars)
// over ClaimMessage(campaignID, recipient, keeper).
// keeper is the account that submits the claim for the recipient, or the recipient itself.
// The claim deletes the link's message card (shared: one claim slot),
// so its storage deposit is refunded to the transaction signer;
// the card is echoed in the Claimed event.
//
// The signed keeper must sign the transaction itself,
// so the storage refund always reaches the keeper the link holder chose:
// a copy of its transaction submitted by anyone else is refused.
// Fixed and sealed links are single use.
// A shared link may be claimed by up to MaxClaims different recipients, once each,
// and only through the campaign's gatekeeper while it still holds the keeper role.
// Gifts cannot be sent to this realm's own address.
//
// Sealed mode: amount and salt open the link's sealed amount; other modes pass 0 and "".
// If the creator sealed more than is left in the pot,
// the rest is paid (event attribute shortfall).
func Claim(
	cur realm,
	campaignID uint64,
	publicKey string,
	recipient, keeper address,
	signature string,
	amount int64,
	salt string,
) int64 {
	assertNoCoins(cur)
	assertNotHalted()

	caller := cur.Previous().Address()
	target := mustCampaign(campaignID)
	now := blockTime()
	must(target.CheckClaimable(now))

	link := mustLink(target, publicKey)
	must(link.CheckClaimable())
	must(campaign.ValidateAddress(recipient, "recipient"))
	must(campaign.ValidateAddress(keeper, "keeper"))

	if recipient == Address() {
		fault.Fail(fault.CodeInvalidArgument, "the coo realm cannot receive gifts")
	}

	must(target.CheckSubmitter(caller, keeper))

	// Revoking a keeper's role stops it gatekeeping at once;
	// the creator then hands the campaign to another keeper (SetGatekeeper).
	if target.IsShared() && !isKeeper(target.Gatekeeper) {
		fault.Fail(fault.CodeUnauthorized, "gatekeeper "+target.Gatekeeper.String()+
			" is no longer a keeper: the creator must set another one")
	}

	if target.IsShared() && store.HasClaimed(target, recipient) {
		fault.Fail(fault.CodeAlreadyClaimed, "this address already claimed from the shared link")
	}

	must(linkkey.VerifyClaim(link.PublicKey, ClaimMessage(target.ID, recipient, keeper), signature))

	paid, shortfall, err := target.ResolveClaim(link, amount, salt)
	must(err)

	gift := assetOf(target.Asset)
	if gift == nil {
		fault.Fail(fault.CodeInactive, "the gift token is no longer registered")
	}

	// Effects before interactions.
	card, err := store.Claim(target, link, recipient, keeper, now, paid)
	must(err)
	payGift(cur, gift, recipient, paid)
	emitClaimed(target, link, paid, shortfall, card)

	return paid
}
