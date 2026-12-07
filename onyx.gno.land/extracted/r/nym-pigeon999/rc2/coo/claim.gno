package coo

import (
	"chain/banker"

	"gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/linkkey/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Claim pays one gift of a campaign to recipient and returns the amount paid.
//
// publicKey identifies the link.
// signature is the link key's ed25519 signature (128 hex chars)
// over ClaimMessage(campaignID, recipient, keeper).
// keeper is the account that submits the claim for the recipient, or the recipient itself.
// The claim deletes the link's message card (a shared link keeps its single card),
// so the VM refunds the card's storage deposit to the transaction signer;
// the card is echoed in the Claimed event.
//
// When the submitter holds the keeper role and relays for someone else (recipient != keeper),
// the claim also pays it the campaign's claim fee (ugnot).
// A self-claim (recipient == keeper), even by a keeper-role account, and a claim submitted
// by an account without the role pay no fee: the fee stays with the campaign
// and Close refunds it to the creator.
//
// The signed keeper must sign the transaction itself,
// so the claim fee and the storage refund always reach the keeper the link holder chose:
// a copy of its transaction submitted by anyone else is refused.
// Fixed and sealed links are single use.
// A shared link may be claimed by up to MaxClaims different recipients, once each,
// and only through the campaign's gatekeeper while it still holds the keeper role,
// at most sharedClaimsPerHour times an hour (ConfigJSON; rate_limited beyond).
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

	if target.IsShared() {
		must(target.CheckClaimWindow(now, config.sharedClaimsPerHour))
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

	var fee int64
	if target.ClaimFee > 0 && recipient != keeper && isKeeper(caller) {
		fee = store.PayClaimFee(target)
	}

	if pay, ok := payoutOf(gift, recipient, paid); ok {
		if pay.token == "" {
			banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
		} else {
			grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
		}
	}

	if pay, ok := payoutOf(nativeAsset{}, caller, fee); ok {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
	}

	emitClaimed(target, link, paid, shortfall, fee, card)

	return paid
}
