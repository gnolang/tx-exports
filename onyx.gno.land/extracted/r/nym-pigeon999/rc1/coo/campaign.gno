package coo

import (
	"chain/banker"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// CreateCampaign opens a gift campaign, takes its deposit and returns its id.
//
//   - asset: "ugnot" or a grc20reg token key.
//     For GRC20 the creator must have approved this realm's address for pot tokens
//     (e.g. in the previous message of the same transaction).
//   - mode: "fixed" (pot split equally, pot % maxClaims == 0),
//     "sealed" (per-link sealed amounts set in AddLinks)
//     or "shared" (one public link, each recipient once, claims submitted only by gatekeeper,
//     which must be a registered keeper).
//   - claimEnd: unix seconds (block time).
//   - gatekeeper: required in shared mode, empty otherwise.
//   - options: opaque client flags (e.g. "pin").
//   - expectedCardLen: the message card size (chars) the creator expects, from ConfigJSON's cardLen.
//     The campaign takes the realm's current card size, which sets the storage deposit of every link,
//     so a change made after the creator read it (e.g. by governance) fails the call
//     instead of silently raising the creator's link costs.
//   - expectedClaimFee: the claim fee (ugnot) the creator expects, from ConfigJSON's claimFee,
//     checked the same way. The campaign keeps it for its whole life.
//
// Attach exactly the service fee (campaignFee + maxClaims * linkFee) plus maxClaims * claimFee ugnot,
// plus pot when the asset is ugnot.
// The service fee goes to the fee collector.
// The claim fees stay with the campaign: each claim pays one to the keeper that submits it,
// and Close refunds the rest.
// The call must be a direct MsgCall.
func CreateCampaign(
	cur realm,
	title, asset, mode string,
	pot, maxClaims, claimEnd int64,
	gatekeeper address,
	options string,
	expectedCardLen int,
	expectedClaimFee int64,
) uint64 {
	assertNotHalted()

	caller := cur.Previous().Address()
	if !canCreate(caller) {
		fault.Fail(fault.CodeUnauthorized, "creator is not allowed; ask the admin to add "+caller.String())
	}

	assertCardLength(expectedCardLen)
	assertClaimFee(expectedClaimFee)

	created, err := campaign.New(campaign.Params{
		Creator:    caller,
		Title:      title,
		Asset:      asset,
		Mode:       mode,
		Options:    options,
		Gatekeeper: gatekeeper,
		Pot:        pot,
		MaxClaims:  maxClaims,
		ClaimEnd:   claimEnd,
		CardLength: config.cardLength,
		ClaimFee:   config.claimFee,
	}, blockTime())
	must(err)

	if created.IsShared() && !isKeeper(gatekeeper) {
		fault.Fail(fault.CodeInvalidArgument, "gatekeeper "+gatekeeper.String()+" is not a registered keeper")
	}

	gift := mustAsset(asset)
	fee, err := config.fees.CreationFee(maxClaims)
	must(err)

	attachedFees := addFees(fee, created.FeeReserve)
	if pulled := checkDeposit(cur.Previous().IsUserCall(), gift, attachedFees, pot); pulled > 0 {
		grc20reg.TransferFrom(0, cur, tokenKeyOf(gift), caller, Address(), pulled)
	}
	store.Open(created)
	if pay, ok := payoutOf(nativeAsset{}, config.feeCollector, fee); ok {
		if pay.token == "" {
			banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
		} else {
			grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
		}
	}
	emitCampaignCreated(created, fee)

	return created.ID
}

// TopUp adds addedClaims more gifts to an open campaign and returns its new MaxClaims.
// Fixed and shared modes need addedPot = addedClaims * AmountPerClaim;
// sealed mode takes any extra amount for links added later.
// Deposits work as in CreateCampaign: link fees only, plus addedClaims * the campaign's claim fee.
// Creator only.
func TopUp(cur realm, campaignID uint64, addedClaims, addedPot int64) int64 {
	assertNotHalted()

	caller := cur.Previous().Address()
	toppedUp := mustOwnedCampaign(caller, campaignID, "top up")
	now := blockTime()
	must(toppedUp.CheckTopUp(addedClaims, addedPot, now))

	gift := mustAsset(toppedUp.Asset)
	fee, err := config.fees.TopUpFee(addedClaims)
	must(err)

	attachedFees := addFees(fee, toppedUp.ClaimFees(addedClaims))
	if pulled := checkDeposit(cur.Previous().IsUserCall(), gift, attachedFees, addedPot); pulled > 0 {
		grc20reg.TransferFrom(0, cur, tokenKeyOf(gift), caller, Address(), pulled)
	}
	store.TopUp(toppedUp, addedClaims, addedPot, now)
	if pay, ok := payoutOf(nativeAsset{}, config.feeCollector, fee); ok {
		if pay.token == "" {
			banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
		} else {
			grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
		}
	}
	emitToppedUp(toppedUp, addedClaims, addedPot, fee)

	return toppedUp.MaxClaims
}

// Extend moves the claim deadline later. It also revives an expired campaign that is not closed.
// It works while the realm is halted,
// so a creator can keep a campaign from expiring while claims are stopped.
// Creator only.
func Extend(cur realm, campaignID uint64, newClaimEnd int64) {
	caller := cur.Previous().Address()
	extended := mustOwnedCampaign(caller, campaignID, "extend")
	must(store.Extend(extended, newClaimEnd, blockTime()))
	emitExtended(extended)
}

// AddLinks registers comma-separated claim keys, at most campaign.MaxLinksPerCall per call,
// and returns the active link count.
// Each entry is "<pubkey hex>" (fixed and shared) or "<pubkey hex>:<seal>" (sealed),
// followed by ":<card>" when the campaign has message cards.
// A shared campaign has exactly one active key. Creator only, while open.
func AddLinks(cur realm, campaignID uint64, entries string) int64 {
	assertNotHalted()

	caller := cur.Previous().Address()
	target := mustOwnedCampaign(caller, campaignID, "add links")
	now := blockTime()
	must(target.CheckOpen(now))

	parsed, err := target.ParseEntries(entries)
	must(err)

	active, err := store.AddLinks(target, parsed, now)
	must(err)
	emitLinksAdded(target, int64(len(parsed)))

	return active
}

// RevokeLink disables an unclaimed link (e.g. it leaked) and deletes its message card,
// so its storage deposit returns to the creator.
// Its gift stays in the reserve: another link may take its place, or it is refunded on Close.
// Creator only.
func RevokeLink(cur realm, campaignID uint64, publicKey string) {
	caller := cur.Previous().Address()
	target := mustOwnedCampaign(caller, campaignID, "revoke links")
	must(target.CheckNotClosed()) // a closed campaign's links are only purged

	link := mustLink(target, publicKey)
	must(store.Revoke(target, link))
	emitLinkRevoked(target, link.PublicKey)
}

// SetPaused pauses or resumes claims of a campaign. Creator only.
func SetPaused(cur realm, campaignID uint64, paused bool) {
	caller := cur.Previous().Address()
	target := mustOwnedCampaign(caller, campaignID, "pause")

	changed, err := target.SetPaused(paused)
	must(err)

	if changed {
		emitPaused(target)
	}
}

// SetGatekeeper hands a shared campaign to another keeper,
// e.g. when its gatekeeper's key leaked or the keeper is gone.
// The new gatekeeper must hold the keeper role.
// It works while the realm is halted,
// so a creator can move away from a compromised gatekeeper before claims resume.
// Creator only, until the campaign is closed.
func SetGatekeeper(cur realm, campaignID uint64, gatekeeper address) {
	caller := cur.Previous().Address()
	target := mustOwnedCampaign(caller, campaignID, "change the gatekeeper")
	must(target.CheckNotClosed())
	must(campaign.ValidateAddress(gatekeeper, "gatekeeper"))

	if target.IsShared() && !isKeeper(gatekeeper) {
		fault.Fail(fault.CodeInvalidArgument, "gatekeeper "+gatekeeper.String()+" is not a registered keeper")
	}

	previous := target.Gatekeeper
	changed, err := target.SetGatekeeper(gatekeeper)
	must(err)

	if changed {
		emitGatekeeperChanged(target, previous)
	}
}

// Close ends a campaign, refunds the unclaimed gifts and the unpaid claim fees to the creator
// and returns the gift refund (the fee refund is in the CampaignClosed event).
// Only the creator may close, at any time;
// an expired campaign stays open (its reserve held for the creator) until the creator closes it.
// Its cost does not grow with the campaign, so the refund always fits in one transaction.
// The link storage is deleted afterwards by Purge. It works while halted.
func Close(cur realm, campaignID uint64) int64 {
	caller := cur.Previous().Address()
	closed := mustCampaign(campaignID)
	now := blockTime()

	must(closed.CheckClose(caller))

	gift := assetOf(closed.Asset)
	refund := payableRefund(gift, closed.GiftReserve)
	store.Close(closed, caller, now, refund)

	if gift != nil {
		if pay, ok := payoutOf(gift, closed.Creator, refund); ok {
			if pay.token == "" {
				banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
			} else {
				grc20reg.Transfer(0, cur, pay.token, pay.to, pay.amount)
			}
		}
	}

	if pay, ok := payoutOf(nativeAsset{}, closed.Creator, closed.RefundedFee); ok {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), pay.to, pay.coins())
	}

	emitClosed(closed, caller)

	return refund
}

// MaxPurgePerCall bounds the storage entries one Purge call deletes.
const MaxPurgePerCall = 100

// Purge deletes up to maxEntries storage entries of a closed campaign
// (link keys, claimants, message cards) and reports whether none are left.
// Call it until it returns true.
// maxEntries outside 1..MaxPurgePerCall (0, negative or larger) means MaxPurgePerCall.
// Only the campaign's creator may purge, so the storage deposit of what it deletes
// (cards and link keys, shared-mode claimant entries) is refunded to the creator.
// It works while halted.
func Purge(cur realm, campaignID uint64, maxEntries int) bool {
	caller := cur.Previous().Address()
	target := mustCampaign(campaignID)
	must(target.CheckPurge(caller))

	if maxEntries <= 0 || maxEntries > MaxPurgePerCall {
		maxEntries = MaxPurgePerCall
	}

	deleted, done := store.Purge(target, maxEntries)
	emitPurged(target, caller, deleted, done)

	return done
}
