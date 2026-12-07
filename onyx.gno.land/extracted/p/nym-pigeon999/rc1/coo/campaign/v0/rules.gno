package campaign

import (
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/linkkey/v0"
)

// This file holds everything a live campaign runs: claims, links, top-ups, deadlines and closing.
// Keeping it in one file (and in methods rather than free functions)
// keeps the code a transaction loads small.

// linkNotFound is the error detail for a link the campaign does not have.
const linkNotFound = "link is not registered for this campaign"

// Link is one registered claim key of a campaign.
// It is a decoded view: changing it does not change storage.
// Fields are exported for reading (views, events); state changes go through the Record*/Mark* methods.
type Link struct {
	PublicKey string // linkkey.PublicKeyLength lowercase hex chars
	// Amount is the gift this link pays, in asset units.
	// Sealed mode: 0 until claimed, then the amount paid; the amount itself is sealed.
	Amount    int64
	Seal      string // sealed mode: linkkey.SealLength hex chars
	Sequence  int64  // registration order: locates the message card
	Claimed   bool
	Revoked   bool
	Recipient address
	Keeper    address
	ClaimedAt int64
}

// Fees are the admin-set service fees in ugnot, paid to the fee collector (the Coo treasury):
// PerCampaign once per created campaign and PerLink per gift (MaxClaims, also when topping up).
type Fees struct {
	PerCampaign int64
	PerLink     int64
}

// ValidateAddress fails unless account is a valid, lowercase address.
// role names the account in the error.
//
// An all-caps bech32 address is valid and names the same account,
// but addresses are compared and stored as strings (creators, claimants, GRC20 balances),
// so it would slip past those checks or reach an unusable ledger entry.
func ValidateAddress(account address, role string) error {
	if !account.IsValid() {
		return fault.InvalidArgument("invalid " + role + " address")
	}

	text := account.String()
	for index := 0; index < len(text); index++ {
		if text[index] >= 'A' && text[index] <= 'Z' {
			return fault.InvalidArgument(role + " address must be lowercase")
		}
	}

	return nil
}

// ValidateAssetKey checks the shape of an asset:
// NativeDenom, or a grc20reg key "<realm path>.<SYMBOL>" of printable ASCII.
// Whether the token exists is the realm's check.
func ValidateAssetKey(asset string) error {
	if asset == NativeDenom {
		return nil
	}

	invalid := fault.InvalidArgument("asset must be " + NativeDenom + " or a grc20reg token key")
	if asset == "" || len(asset) > MaxAssetLength || !strings.Contains(asset, ".") {
		return invalid
	}

	for index := 0; index < len(asset); index++ {
		if asset[index] <= ' ' || asset[index] >= 0x7f {
			return invalid
		}
	}

	return nil
}

// IsNative reports whether the gifts are the native coin.
func (c *Campaign) IsNative() bool {
	return c.Asset == NativeDenom
}

// IsShared reports whether this is a shared (QR) campaign.
func (c *Campaign) IsShared() bool {
	return c.Mode == ModeShared
}

// IsSealed reports whether links carry sealed amounts.
func (c *Campaign) IsSealed() bool {
	return c.Mode == ModeSealed
}

// ActiveLinks is the number of registered, non-revoked keys.
func (c *Campaign) ActiveLinks() int64 {
	return c.LinkCount - c.RevokedCount
}

// linkLimit is the most active links the campaign may have:
// one public link for a shared campaign, else one per gift.
func (c *Campaign) linkLimit() int64 {
	if c.IsShared() {
		return 1
	}

	return c.MaxClaims
}

// CheckOpen fails once the campaign is closed or expired.
func (c *Campaign) CheckOpen(now int64) error {
	if c.Closed {
		return fault.Inactive("campaign is closed")
	}

	if now >= c.ClaimEnd {
		return fault.Inactive("campaign is expired")
	}

	return nil
}

// CheckNotClosed fails once the campaign is closed.
func (c *Campaign) CheckNotClosed() error {
	if c.Closed {
		return fault.Inactive("campaign is closed")
	}

	return nil
}

// CheckClaimable fails unless the campaign is active: open and not paused.
func (c *Campaign) CheckClaimable(now int64) error {
	if err := c.CheckOpen(now); err != nil {
		return err
	}

	if c.Paused {
		return fault.Inactive("campaign is paused")
	}

	return nil
}

// CheckCreator fails unless account created the campaign.
// action names the refused action in the error.
func (c *Campaign) CheckCreator(account address, action string) error {
	if account == "" || account != c.Creator {
		return fault.Unauthorized("only the campaign creator can " + action)
	}

	return nil
}

// CheckSubmitter fails when submitter may not claim for keeper.
//
// The signed keeper must submit the claim itself:
// the claim fee goes to the transaction signer,
// so a copy of the keeper's transaction sent by anyone else
// (e.g. front-running it from the mempool) is refused.
// Shared links are claimed only through the gatekeeper, which must also be the signed keeper,
// and only while gifts are left.
func (c *Campaign) CheckSubmitter(submitter, keeper address) error {
	if !c.IsShared() {
		if submitter == "" || submitter != keeper {
			return fault.Unauthorized("the signed keeper " + keeper.String() + " must submit the claim")
		}

		return nil
	}

	if submitter != c.Gatekeeper || keeper != c.Gatekeeper {
		return fault.Unauthorized("shared links are claimed through the campaign gatekeeper " + c.Gatekeeper.String())
	}

	if c.ClaimedCount >= c.MaxClaims {
		return fault.AlreadyClaimed("all gifts of this shared link are taken")
	}

	return nil
}

// CheckClose fails unless closer may close the campaign: only its creator may, at any time.
// An expired campaign stays open until the creator closes it;
// its reserve stays held for the creator meanwhile.
func (c *Campaign) CheckClose(closer address) error {
	if c.Closed {
		return fault.Inactive("campaign is already closed")
	}

	return c.CheckCreator(closer, "close")
}

// CheckPurge fails unless purger may purge the campaign:
// it must be closed with link storage left to delete, and purger must be its creator.
// The storage deposit a purge frees goes to the transaction signer,
// so it always goes back to the creator.
func (c *Campaign) CheckPurge(purger address) error {
	if !c.Closed {
		return fault.InvalidArgument("close the campaign before purging its storage")
	}

	if c.Purged {
		return fault.Inactive("campaign storage is already purged")
	}

	return c.CheckCreator(purger, "purge")
}

// CheckAddLinks validates registering count more links at now.
func (c *Campaign) CheckAddLinks(count, now int64) error {
	if err := c.CheckOpen(now); err != nil {
		return err
	}

	if count <= 0 || count > MaxLinksPerCall {
		return fault.InvalidArgument("add 1.." + strconv.Itoa(MaxLinksPerCall) + " links per call")
	}

	// count is at most MaxLinksPerCall and the counters at most MaxSequence+1,
	// so the sums below cannot overflow.
	if c.ActiveLinks()+count > c.linkLimit() {
		return fault.InvalidArgument("active links would exceed " + strconv.FormatInt(c.linkLimit(), 10))
	}

	if c.LinkCount+count > MaxSequence+1 {
		return fault.InvalidArgument("this campaign has registered too many links; create a new one")
	}

	return nil
}

// CheckTopUp validates adding addedClaims gifts and addedPot to the pot at now.
// Fixed and shared modes need addedPot = addedClaims * AmountPerClaim;
// sealed mode takes any extra amount that keeps at least 1 per gift, as on creation.
func (c *Campaign) CheckTopUp(addedClaims, addedPot, now int64) error {
	if err := c.CheckOpen(now); err != nil {
		return err
	}

	if addedClaims < 0 || addedPot < 0 || (addedClaims == 0 && addedPot == 0) {
		return fault.InvalidArgument("add some claims or pot")
	}

	if addedClaims > MaxLinksPerCampaign-c.MaxClaims {
		return fault.InvalidArgument("maxClaims would exceed " + strconv.FormatInt(MaxLinksPerCampaign, 10))
	}

	if !c.IsSealed() {
		// addedClaims is not negative: bound the product before computing it.
		overflows := c.AmountPerClaim > 0 && addedClaims > maxInt64/c.AmountPerClaim
		if overflows || addedPot != addedClaims*c.AmountPerClaim {
			return fault.InvalidArgument("addPot must be addClaims * amountPerClaim (" +
				strconv.FormatInt(c.AmountPerClaim, 10) + ")")
		}
	}

	// addedPot is not negative, so only the upper bound can be crossed.
	if c.GiftReserve > maxInt64-addedPot || c.Pot > maxInt64-addedPot {
		return fault.InvalidArgument("pot overflows")
	}

	// Both claim counts are bounded by MaxLinksPerCampaign.
	if c.IsSealed() && c.Pot+addedPot < c.MaxClaims+addedClaims {
		return fault.InvalidArgument("pot must stay at least 1 per link in sealed mode")
	}

	return nil
}

// checkClaimEnd checks a deadline (unix seconds) against the claim window bounds at now.
// name is the argument named in the error.
// A now whose longest window overflows is refused as a whole.
func (c *Campaign) checkClaimEnd(claimEnd, now int64, name string) error {
	if now > maxInt64-MaxClaimWindowSeconds ||
		claimEnd < now+MinClaimWindowSeconds || claimEnd > now+MaxClaimWindowSeconds {
		return fault.InvalidArgument(name + " must be between now+" + strconv.FormatInt(MinClaimWindowSeconds, 10) +
			"s and now+" + strconv.FormatInt(MaxClaimWindowSeconds, 10) + "s")
	}

	return nil
}

// ResolveClaim returns what a claim of link pays and the shortfall:
// how much a sealed-mode seal asked for beyond what was left in the pot.
//
// Sealed mode: amount and salt must open the link's seal;
// if the creator sealed more than is left, the rest is paid.
// Other modes pay the link's amount with no shortfall (amount and salt are ignored).
func (c *Campaign) ResolveClaim(link *Link, amount int64, salt string) (int64, int64, error) {
	if link == nil {
		return 0, 0, fault.NotFound(linkNotFound)
	}

	if !c.IsSealed() {
		return link.Amount, 0, nil
	}

	if amount <= 0 || len(salt) != linkkey.SaltLength || !linkkey.IsLowerHex(salt) {
		return 0, 0, fault.InvalidArgument("sealed mode claims reveal the amount and a 32 hex char salt")
	}

	fault.Invariant(len(link.Seal) == linkkey.SealLength, "corrupt seal")

	if !linkkey.OpensSeal(link.Seal, c.ID, link.PublicKey, amount, salt) {
		return 0, 0, fault.BadSignature("amount does not open the sealed link")
	}

	if c.GiftReserve <= 0 {
		return 0, 0, fault.Inactive("the pot is empty")
	}

	if amount > c.GiftReserve {
		return c.GiftReserve, amount - c.GiftReserve, nil
	}

	return amount, 0, nil
}

// RecordLinksAdded counts count newly registered links (checked with CheckAddLinks).
func (c *Campaign) RecordLinksAdded(count int64) {
	fault.Invariant(count > 0 && count <= MaxLinksPerCall, "unchecked link registration")
	fault.Invariant(c.LinkCount+count <= MaxSequence+1, "link sequence exhausted")
	fault.Invariant(c.ActiveLinks()+count <= c.linkLimit(), "active links exceed the limit")

	c.LinkCount += count
}

// RecordRevoked counts one revoked link.
func (c *Campaign) RecordRevoked() {
	fault.Invariant(c.RevokedCount < c.LinkCount, "more revoked than registered links")

	c.RevokedCount++
}

// ApplyTopUp adds gifts and pot (checked with CheckTopUp).
func (c *Campaign) ApplyTopUp(addedClaims, addedPot, now int64) {
	fault.Invariant(c.CheckTopUp(addedClaims, addedPot, now) == nil, "unchecked top-up")

	c.MaxClaims += addedClaims
	c.Pot += addedPot
	c.GiftReserve += addedPot
	c.FeeReserve += c.ClaimFees(addedClaims)
}

// Extend moves the deadline to newClaimEnd, later only.
// It also revives an expired campaign that is not closed.
func (c *Campaign) Extend(newClaimEnd, now int64) error {
	if err := c.CheckNotClosed(); err != nil {
		return err
	}

	if newClaimEnd <= c.ClaimEnd {
		return fault.InvalidArgument("newClaimEnd must be later than the current one")
	}

	if err := c.checkClaimEnd(newClaimEnd, now, "newClaimEnd"); err != nil {
		return err
	}

	c.ClaimEnd = newClaimEnd

	return nil
}

// SetPaused pauses or resumes claims and reports whether it changed.
func (c *Campaign) SetPaused(paused bool) (bool, error) {
	if err := c.CheckNotClosed(); err != nil {
		return false, err
	}

	if c.Paused == paused {
		return false, nil
	}

	c.Paused = paused

	return true, nil
}

// SetGatekeeper hands a shared campaign to another gatekeeper and reports whether it changed.
// Shared links are public, so the gatekeeper's bot defense is all that guards the gifts:
// the creator must be able to move away from a gatekeeper that is compromised or gone.
func (c *Campaign) SetGatekeeper(gatekeeper address) (bool, error) {
	if !c.IsShared() {
		return false, fault.InvalidArgument("only shared campaigns have a gatekeeper")
	}

	if err := c.CheckNotClosed(); err != nil {
		return false, err
	}

	if err := ValidateAddress(gatekeeper, "gatekeeper"); err != nil {
		return false, err
	}

	if c.Gatekeeper == gatekeeper {
		return false, nil
	}

	c.Gatekeeper = gatekeeper

	return true, nil
}

// RecordClaim counts a claim paying amount out of the reserve (resolved with ResolveClaim).
// Every claim is one of MaxClaims gifts, and fixed and shared gifts pay exactly AmountPerClaim.
func (c *Campaign) RecordClaim(amount int64) {
	fault.Invariant(amount > 0 && amount <= c.GiftReserve, "claim exceeds the reserve")
	fault.Invariant(c.IsSealed() || amount == c.AmountPerClaim, "claim amount differs from the amount per claim")
	fault.Invariant(c.ClaimedCount >= 0 && c.ClaimedCount < c.MaxClaims, "all gifts are claimed")
	// amount is positive, so only the upper bound can be crossed.
	fault.Invariant(c.ClaimedAmount <= maxInt64-amount, "claimed amount overflows")

	c.ClaimedCount++
	c.ClaimedAmount += amount
	c.GiftReserve -= amount
}

// RecordClose closes the campaign at now (checked with CheckClose).
// refund is what the realm pays back to the creator, 0..GiftReserve; the whole reserve is released.
// It returns the released reserve.
func (c *Campaign) RecordClose(now, refund int64) int64 {
	fault.Invariant(!c.Closed, "campaign closed twice")
	fault.Invariant(refund >= 0 && refund <= c.GiftReserve, "refund out of range")

	released := c.GiftReserve
	c.Closed = true
	c.ClosedAt = now
	c.GiftReserve = 0
	c.RefundedGift = refund
	// Unpaid claim fees are always refunded in full: they are ugnot this realm holds.
	c.RefundedFee = c.FeeReserve
	c.FeeReserve = 0

	return released
}

// ValidateClaimFee checks a claim fee: 0..MaxClaimFee ugnot.
func ValidateClaimFee(fee int64) error {
	if fee < 0 || fee > MaxClaimFee {
		return fault.InvalidArgument("claim fee must be 0.." + strconv.FormatInt(MaxClaimFee, 10) + " ugnot")
	}

	return nil
}

// ClaimFees is the claim fee deposit of claims gifts.
// ClaimFee <= MaxClaimFee and claims <= MaxLinksPerCampaign, so it cannot overflow.
func (c *Campaign) ClaimFees(claims int64) int64 {
	fault.Invariant(claims >= 0 && claims <= MaxLinksPerCampaign, "claim count out of range")
	fault.Invariant(c.ClaimFee >= 0 && c.ClaimFee <= MaxClaimFee, "claim fee out of range")

	return c.ClaimFee * claims
}

// RecordFeePaid takes one claim fee out of the fee reserve, paid to the keeper that submitted a claim.
func (c *Campaign) RecordFeePaid() {
	fault.Invariant(c.ClaimFee > 0 && c.FeeReserve >= c.ClaimFee, "claim fee exceeds the fee reserve")

	c.FeeReserve -= c.ClaimFee
}

// CheckClaimWindow fails when a shared campaign already took limit claims
// in the current window of ClaimWindowSeconds.
// The limit caps what the gatekeeper can pay out in an hour,
// so a compromised gatekeeper key leaves the creator time to pause the campaign or move it.
// Other modes have no limit.
func (c *Campaign) CheckClaimWindow(now, limit int64) error {
	if !c.IsShared() {
		return nil
	}

	fault.Invariant(limit > 0, "claim limit must be positive")

	if c.windowClaimsAt(now) >= limit {
		return fault.RateLimited("this shared link took its " + strconv.FormatInt(limit, 10) +
			" claims of the hour; try again after " + strconv.FormatInt(c.WindowStart+ClaimWindowSeconds, 10))
	}

	return nil
}

// RecordWindowClaim counts a shared claim at now in the claim window,
// starting a new window when the current one is over.
func (c *Campaign) RecordWindowClaim(now int64) {
	if !c.IsShared() {
		return
	}

	if c.windowClaimsAt(now) == 0 {
		c.WindowStart = now
		c.WindowClaims = 0
	}

	c.WindowClaims++
}

// windowClaimsAt is the number of claims counted in the window that holds now (0 once it is over).
func (c *Campaign) windowClaimsAt(now int64) int64 {
	if c.WindowClaims == 0 || now >= c.WindowStart+ClaimWindowSeconds || now < c.WindowStart {
		return 0
	}

	return c.WindowClaims
}

// AssignID sets the id storage gives a new campaign.
func (c *Campaign) AssignID(id uint64) {
	fault.Invariant(c.ID == 0, "campaign already has an id")
	fault.Invariant(id > 0, "campaign id must be positive")

	c.ID = id
}

// SetShardDepth records how storage spreads the campaign's links and claimants.
// The depth only grows.
func (c *Campaign) SetShardDepth(depth int) {
	fault.Invariant(depth >= c.ShardDepth, "shard depth cannot shrink")
	c.ShardDepth = depth
}

// MarkPurged records that storage deleted the closed campaign's links, claimants and cards.
func (c *Campaign) MarkPurged() {
	fault.Invariant(c.Closed, "only a closed campaign is purged")

	c.Purged = true
}

// RecordClaim fills the link's claim details: who received amount, through which keeper, at now.
// A single-use link is also marked claimed (see MarkClaimed);
// a shared link stays open for the next claimant.
func (l *Link) RecordClaim(recipient, keeper address, now, amount int64) {
	l.Recipient = recipient
	l.Keeper = keeper
	l.ClaimedAt = now
	l.Amount = amount
}

// MarkClaimed closes a single-use link after its claim.
func (l *Link) MarkClaimed() {
	l.Claimed = true
}

// MarkRevoked closes a link revoked by the creator.
func (l *Link) MarkRevoked() {
	l.Revoked = true
}

// CheckClaimable fails for missing (nil), revoked or already claimed links.
func (l *Link) CheckClaimable() error {
	if l == nil {
		return fault.NotFound(linkNotFound)
	}

	if l.Revoked {
		return fault.Inactive("link was revoked by the creator")
	}

	if l.Claimed {
		return fault.AlreadyClaimed("link was already claimed")
	}

	return nil
}

// CheckRevocable fails unless the link exists and is open.
func (l *Link) CheckRevocable() error {
	if l == nil {
		return fault.NotFound(linkNotFound)
	}

	if l.Revoked {
		return fault.Inactive("link is already revoked")
	}

	if l.Claimed {
		return fault.AlreadyClaimed("link was already claimed")
	}

	return nil
}

// Validate rejects negative fees, and fees that would overflow for the largest campaign.
func (f Fees) Validate() error {
	if f.PerCampaign < 0 || f.PerLink < 0 {
		return fault.InvalidArgument("fees must not be negative")
	}

	_, err := f.CreationFee(MaxLinksPerCampaign)

	return err
}

// CreationFee is the fee for creating a campaign of maxClaims gifts.
func (f Fees) CreationFee(maxClaims int64) (int64, error) {
	linkFees, err := f.TopUpFee(maxClaims)
	if err != nil {
		return 0, err
	}

	if (f.PerCampaign > 0 && linkFees > maxInt64-f.PerCampaign) ||
		(f.PerCampaign < 0 && linkFees < minInt64-f.PerCampaign) {
		return 0, fault.InvalidArgument("service fee overflows")
	}

	return linkFees + f.PerCampaign, nil
}

// TopUpFee is the fee for adding addedClaims gifts to a campaign.
func (f Fees) TopUpFee(addedClaims int64) (int64, error) {
	if addedClaims < 0 {
		return 0, fault.InvalidArgument("gift count must not be negative")
	}

	// addedClaims is not negative: bound PerLink before multiplying.
	if addedClaims > 0 && (f.PerLink > maxInt64/addedClaims || f.PerLink < minInt64/addedClaims) {
		return 0, fault.InvalidArgument("link fees overflow")
	}

	return f.PerLink * addedClaims, nil
}
