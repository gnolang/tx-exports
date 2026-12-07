package coo

import (
	"strconv"

	"gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/linkkey/v0"
	"gno.land/p/nt/bptree/v0"
)

const (
	// Campaigns spread their link keys and claimants over buckets as they grow,
	// so the bucket a claim rewrites stays near 128 keys:
	// one bucket up to shallowShardsAbove gifts,
	// 16 link buckets (first hex char) and 32 claimant sets up to deepShardsAbove,
	// then 256 link buckets (first two hex chars).
	shallowShardsAbove int64 = 128
	deepShardsAbove    int64 = 2048
	// MaxPageSize bounds every listing.
	MaxPageSize = 100
	// maxInt64 bounds a reserve.
	maxInt64 int64 = 1<<63 - 1
	// keySeparator separates the parts of a tree key.
	// A campaign's keys end before decimalKey(id)+"0", as '0' sorts right after '/'.
	keySeparator = "/"
	// zeros pads numbers by slicing.
	// It is 20 long: the width of a uint64 tree key, the widest padded number.
	zeros = "00000000000000000000"
)

// Store is all Coo state of one realm.
// Its methods apply a campaign transition together with the storage it implies,
// so indexes, packed links, cards and reserves never drift from the campaign records.
type Store struct {
	campaigns *CampaignStore
	links     *LinkStore
	claimants *ClaimantStore
	cards     *CardStore
	reserves  *ReserveBook
}

// New returns an empty store.
func New() *Store {
	return &Store{
		campaigns: newCampaignStore(),
		links:     newLinkStore(),
		claimants: newClaimantStore(),
		cards:     newCardStore(),
		reserves:  newReserveBook(),
	}
}

// Campaigns exposes the campaign records and their indexes.
func (s *Store) Campaigns() *CampaignStore {
	return s.campaigns
}

// Reserves exposes the per-asset gift reserves.
func (s *Store) Reserves() *ReserveBook {
	return s.reserves
}

// Open saves a new campaign (from campaign.New), assigns its id, prepares its claimant sets
// and books its pot and claim fees as reserves.
// The caller has collected the deposit.
func (s *Store) Open(c *campaign.Campaign) uint64 {
	fault.Invariant(c != nil, "nil campaign")
	fault.Invariant(c.Pot > 0 && c.GiftReserve == c.Pot && !c.Closed, "campaign reserve mismatch")

	c.SetShardDepth(shardDepthFor(c.MaxClaims))

	id := s.campaigns.insert(c)
	s.claimants.prepare(c)
	s.reserves.Change(c.Asset, c.Pot)
	s.reserves.Change(campaign.NativeDenom, c.FeeReserve)

	return id
}

// TopUp adds gifts and pot, checked with Campaign.CheckTopUp.
// The caller has collected the deposit.
func (s *Store) TopUp(c *campaign.Campaign, addedClaims, addedPot, now int64) {
	fault.Invariant(c != nil, "nil campaign")

	c.ApplyTopUp(addedClaims, addedPot, now)

	if depth := shardDepthFor(c.MaxClaims); depth > c.ShardDepth {
		previous := c.ShardDepth
		c.SetShardDepth(depth)
		s.links.reshard(c, previous)

		if previous == 0 {
			s.claimants.reshard(c)
		}
	}

	s.reserves.Change(c.Asset, addedPot)
	s.reserves.Change(campaign.NativeDenom, c.ClaimFees(addedClaims))
}

// shardDepthFor is the shard depth of a campaign of maxClaims gifts (see shallowShardsAbove).
func shardDepthFor(maxClaims int64) int {
	switch {
	case maxClaims > deepShardsAbove:
		return 2
	case maxClaims > shallowShardsAbove:
		return 1
	default:
		return 0
	}
}

// Extend moves the deadline (see Campaign.Extend).
func (s *Store) Extend(c *campaign.Campaign, newClaimEnd, now int64) error {
	fault.Invariant(c != nil, "nil campaign")

	return c.Extend(newClaimEnd, now)
}

// AddLinks registers parsed entries (from Campaign.ParseEntries) as links with their cards
// and returns the active link count.
// The whole batch is checked first, so it is registered entirely or not at all.
func (s *Store) AddLinks(c *campaign.Campaign, entries []campaign.Entry, now int64) (int64, error) {
	fault.Invariant(c != nil, "nil campaign")

	count := int64(len(entries))
	if err := c.CheckAddLinks(count, now); err != nil {
		return 0, err
	}

	if err := s.checkEntries(c, entries); err != nil {
		return 0, err
	}

	for index, entry := range entries {
		sequence := c.LinkCount + int64(index)
		err := s.links.Add(c, entry.PublicKey, entry.Seal, sequence)
		fault.Invariant(err == nil, "checked link rejected")
		s.cards.Put(c, sequence, entry.Card)
	}

	c.RecordLinksAdded(count)

	return c.ActiveLinks(), nil
}

// checkEntries fails unless every entry matches the campaign format,
// is a new key and fits its bucket.
func (s *Store) checkEntries(c *campaign.Campaign, entries []campaign.Entry) error {
	sealLength := 0
	if c.IsSealed() {
		sealLength = linkkey.SealLength
	}

	seen := make(map[string]bool, len(entries))
	added := map[string]int{} // bucket key -> keys of this batch

	for _, entry := range entries {
		publicKey := entry.PublicKey
		if len(publicKey) != linkkey.PublicKeyLength || len(entry.Seal) != sealLength ||
			len(entry.Card) != c.CardLength {
			return fault.InvalidArgument("entry does not match the campaign format " + c.EntryFormat())
		}

		bucket, _, found := s.links.lookup(c, publicKey)
		if found || seen[publicKey] {
			return fault.InvalidArgument("duplicate public key " + publicKey)
		}

		seen[publicKey] = true
		key := s.links.bucketKey(c, publicKey)
		added[key]++

		size := added[key]
		if bucket != nil {
			size += bucket.size()
		}

		if size > maxBucketKeys {
			return s.links.errBucketFull(c, publicKey)
		}
	}

	return nil
}

// Link returns a registered link by normalized public key, or nil.
func (s *Store) Link(c *campaign.Campaign, publicKey string) *campaign.Link {
	return s.links.Get(c, publicKey)
}

// IterateLinks visits a campaign's links in public key order,
// after the normalized key after ("" for the first).
// visit returns true to stop.
func (s *Store) IterateLinks(c *campaign.Campaign, after string, visit func(link *campaign.Link) bool) {
	s.links.Iterate(c, after, visit)
}

// Card is the stored message card of link: "" once claimed or revoked.
// A shared link keeps its card.
func (s *Store) Card(c *campaign.Campaign, link *campaign.Link) string {
	if link == nil {
		return ""
	}

	return s.cards.Get(c, link.Sequence)
}

// HasClaimed reports whether account claimed from a shared campaign.
func (s *Store) HasClaimed(c *campaign.Campaign, account address) bool {
	return s.claimants.Has(c, account)
}

// Revoke disables an open link and deletes its card.
// Its gift stays in the reserve.
func (s *Store) Revoke(c *campaign.Campaign, link *campaign.Link) error {
	fault.Invariant(c != nil && link != nil, "nil campaign or link")

	if err := c.CheckNotClosed(); err != nil {
		return err
	}

	if err := link.CheckRevocable(); err != nil {
		return err
	}

	s.links.MarkRevoked(c, link.PublicKey)
	s.cards.Drop(c, link.Sequence)
	c.RecordRevoked()
	link.MarkRevoked()

	return nil
}

// Claim records a claim of link paying amount (from Campaign.ResolveClaim)
// and returns the link's card.
// A single-use link is marked claimed and loses its card;
// a shared claim records the claimant and counts in the campaign's claim window.
// The caller pays the gift afterwards.
func (s *Store) Claim(
	c *campaign.Campaign, link *campaign.Link, recipient, keeper address, now, amount int64,
) (string, error) {
	fault.Invariant(c != nil && link != nil, "nil campaign or link")

	if err := c.CheckClaimable(now); err != nil {
		return "", err
	}

	if err := link.CheckClaimable(); err != nil {
		return "", err
	}

	if err := campaign.ValidateAddress(recipient, "recipient"); err != nil {
		return "", err
	}

	if err := campaign.ValidateAddress(keeper, "keeper"); err != nil {
		return "", err
	}

	if c.IsShared() && c.ClaimedCount >= c.MaxClaims {
		return "", fault.AlreadyClaimed("all gifts of this shared link are taken")
	}

	fault.Invariant(amount > 0 && amount <= c.GiftReserve, "claim exceeds the reserve")

	link.RecordClaim(recipient, keeper, now, amount)

	card, err := s.recordClaim(c, link)
	if err != nil {
		return "", err
	}

	c.RecordClaim(amount)
	c.RecordWindowClaim(now)
	s.reserves.Change(c.Asset, -amount)

	return card, nil
}

// PayClaimFee takes one claim fee of c out of the reserves, for the keeper that submitted a claim,
// and returns it. The caller sends it.
func (s *Store) PayClaimFee(c *campaign.Campaign) int64 {
	fault.Invariant(c != nil, "nil campaign")

	c.RecordFeePaid()
	s.reserves.Change(campaign.NativeDenom, -c.ClaimFee)

	return c.ClaimFee
}

// recordClaim writes the claim of link to the link or claimant storage
// and returns the card the recipient gets.
// A single-use link's card is deleted: the VM refunds its storage deposit to the claim's signer.
// A shared link's card is read by every recipient, so it stays until Purge.
func (s *Store) recordClaim(c *campaign.Campaign, link *campaign.Link) (string, error) {
	if !c.IsShared() {
		s.links.MarkClaimed(c, link)
		link.MarkClaimed()

		return s.cards.Drop(c, link.Sequence), nil
	}

	if err := s.claimants.Add(c, link.Recipient); err != nil {
		return "", err
	}

	return s.cards.Get(c, link.Sequence), nil
}

// Close ends a campaign (checked with Campaign.CheckClose).
// It records refund (0..GiftReserve, what the realm can actually pay back)
// and releases the whole gift reserve and the unpaid claim fees (c.RefundedFee, refunded in full).
// It does a fixed amount of work whatever the campaign's size,
// so returning the funds can never run out of gas: the link storage stays until Purge deletes it.
func (s *Store) Close(c *campaign.Campaign, closer address, now, refund int64) {
	fault.Invariant(c != nil, "nil campaign")
	fault.Invariant(c.CheckClose(closer) == nil, "unchecked close")

	released := c.RecordClose(now, refund)
	s.reserves.Change(c.Asset, -released)
	s.reserves.Change(campaign.NativeDenom, -c.RefundedFee)
}

// Purge deletes up to limit (>= 1) tree entries of a closed campaign's link storage
// (link buckets, claimant sets and message cards)
// and returns how many it deleted and whether none are left.
// It is checked with Campaign.CheckPurge, and the last call marks the campaign purged.
func (s *Store) Purge(c *campaign.Campaign, limit int) (int, bool) {
	fault.Invariant(c != nil, "nil campaign")
	fault.Invariant(c.Closed && !c.Purged, "unchecked purge")
	fault.Invariant(limit > 0, "purge limit must be positive")

	trees := []*bptree.BPTree{s.links.buckets, s.claimants.sets, s.cards.cards}
	deleted := 0

	for _, tree := range trees {
		if deleted < limit {
			deleted += removeCampaignKeys(tree, c, limit-deleted)
		}
	}

	for _, tree := range trees {
		if hasCampaignKeys(tree, c) {
			return deleted, false
		}
	}

	c.MarkPurged()

	return deleted, true
}

// CampaignStore holds the campaigns and their indexes.
type CampaignStore struct {
	byID      *bptree.BPTree // decimalKey(id) -> *campaign.Campaign
	byCreator *bptree.BPTree // creator/decimalKey(id) -> uint64 id
	lastID    uint64
}

// newCampaignStore returns an empty store.
func newCampaignStore() *CampaignStore {
	return &CampaignStore{byID: bptree.NewBPTree32(), byCreator: bptree.NewBPTree32()}
}

// Count is the number of campaigns ever created, which is the last id.
func (s *CampaignStore) Count() uint64 {
	return s.lastID
}

// Get returns the campaign, or nil.
func (s *CampaignStore) Get(id uint64) *campaign.Campaign {
	if id == 0 || id > s.lastID {
		return nil
	}

	value := s.byID.Get(decimalKey(id))
	if value == nil {
		return nil
	}

	found, ok := value.(*campaign.Campaign)
	fault.Invariant(ok && found != nil && found.ID == id, "corrupt campaign")

	return found
}

// insert assigns the next id to a new campaign and indexes it.
func (s *CampaignStore) insert(c *campaign.Campaign) uint64 {
	fault.Invariant(c.ID == 0, "campaign already saved")
	fault.Invariant(s.lastID < ^uint64(0), "campaign ids exhausted")

	s.lastID++
	c.AssignID(s.lastID)
	s.byID.Set(decimalKey(c.ID), c)
	s.byCreator.Set(s.creatorKey(c.Creator, c.ID), c.ID)

	return c.ID
}

// creatorKey orders a creator's campaigns by id.
func (s *CampaignStore) creatorKey(creator address, id uint64) string {
	return creator.String() + keySeparator + decimalKey(id)
}

// IterateByCreator visits creator's campaigns newest first,
// starting below beforeID (0: from the newest), at most limit of them
// (a limit outside 1..MaxPageSize means MaxPageSize).
// visit returns true to stop.
// Pass the last visited id as beforeID for the next page.
func (s *CampaignStore) IterateByCreator(creator address, beforeID uint64, limit int,
	visit func(c *campaign.Campaign) bool,
) {
	if creator == "" || visit == nil {
		return
	}

	limit = s.pageSize(limit)
	visited := 0
	start := creator.String() + keySeparator
	// ReverseIterate includes end; ids start at 1, so beforeID 1 visits none.
	end := creator.String() + "0"
	if beforeID > 0 {
		end = s.creatorKey(creator, beforeID-1)
	}

	s.byCreator.ReverseIterate(start, end, func(_ string, value any) bool {
		id, ok := value.(uint64)
		fault.Invariant(ok, "corrupt creator index")

		found := s.Get(id)
		fault.Invariant(found != nil, "indexed campaign missing")

		visited++

		return visit(found) || visited >= limit
	})
}

// pageSize clamps a requested listing size to 1..MaxPageSize.
func (s *CampaignStore) pageSize(limit int) int {
	if limit <= 0 || limit > MaxPageSize {
		return MaxPageSize
	}

	return limit
}

// ReserveBook tracks, per asset, the gifts held for open campaigns.
// The realm's balance of each asset must cover its reserve.
type ReserveBook struct {
	amounts *bptree.BPTree // asset -> int64, non-zero reserves only
}

// newReserveBook returns an empty book.
func newReserveBook() *ReserveBook {
	return &ReserveBook{amounts: bptree.NewBPTree32()}
}

// Of is the reserve of asset.
func (b *ReserveBook) Of(asset string) int64 {
	value := b.amounts.Get(asset)
	if value == nil {
		return 0
	}

	amount, ok := value.(int64)
	fault.Invariant(ok, "corrupt reserve")

	return amount
}

// Change moves the reserve of asset by delta. It never goes negative.
func (b *ReserveBook) Change(asset string, delta int64) {
	if delta == 0 {
		return
	}

	// A stored reserve is positive, so only a positive delta can overflow.
	current := b.Of(asset)
	fault.Invariant(delta < 0 || current <= maxInt64-delta, "reserve of "+asset+" overflows")

	next := current + delta
	fault.Invariant(next >= 0, "reserve of "+asset+" would go negative")

	if next == 0 {
		b.amounts.Remove(asset)

		return
	}

	b.amounts.Set(asset, next)
}

// Iterate visits the non-zero reserves in asset order; visit returns true to stop.
func (b *ReserveBook) Iterate(visit func(asset string, amount int64) bool) {
	b.IterateAfter("", visit)
}

// IterateAfter is Iterate starting after the asset key after ("" for the first one), for paging.
func (b *ReserveBook) IterateAfter(after string, visit func(asset string, amount int64) bool) {
	if visit == nil {
		return
	}

	b.amounts.Iterate(after, "", func(asset string, value any) bool {
		if asset == after {
			return false
		}

		amount, ok := value.(int64)
		fault.Invariant(ok, "corrupt reserve")

		return visit(asset, amount)
	})
}

// decimalKey is value zero-padded to 20 digits, so keys sort numerically.
// A campaign's keys in the per-campaign trees start with decimalKey(id)+keySeparator.
func decimalKey(value uint64) string {
	digits := strconv.FormatUint(value, 10)

	return zeros[len(digits):] + digits
}

// removeCampaignKeys deletes up to limit of a campaign's keys from a per-campaign tree
// and returns how many it deleted.
// Keys are collected first: the tree must not change while it is iterated.
func removeCampaignKeys(tree *bptree.BPTree, c *campaign.Campaign, limit int) int {
	var keys []string

	id := decimalKey(c.ID)

	tree.Iterate(id+keySeparator, id+"0", func(key string, _ any) bool {
		keys = append(keys, key)

		return len(keys) >= limit
	})

	for _, key := range keys {
		tree.Remove(key)
	}

	return len(keys)
}

// hasCampaignKeys reports whether a per-campaign tree still holds a key of the campaign.
func hasCampaignKeys(tree *bptree.BPTree, c *campaign.Campaign) bool {
	found := false
	id := decimalKey(c.ID)

	tree.Iterate(id+keySeparator, id+"0", func(_ string, _ any) bool {
		found = true

		return true
	})

	return found
}
