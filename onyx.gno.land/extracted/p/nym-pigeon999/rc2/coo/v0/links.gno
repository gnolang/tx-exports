package coo

import (
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc2/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/fault/v0"
	"gno.land/p/nym-pigeon999/rc2/coo/linkkey/v0"
	"gno.land/p/nt/bptree/v0"
)

const (
	// addressLength is the length of a bech32 address ("g1" + 38 chars).
	addressLength = 40
	// amountLength is the width of a sealed-mode amount (hex int64).
	amountLength = 16
	// sequenceLength is the width of a link's sequence number (hex).
	// It covers campaign.MaxSequence.
	sequenceLength = 6
	// claimTimeLength is the width of the claim time in a claim record.
	claimTimeLength = 10
	// recordLength is the claim slot of a single-use link:
	// "recipient keeper claimedAt" as 40 + 40 + 10 chars, blank until claimed.
	recordLength = 2*addressLength + claimTimeLength
	// maxBucketKeys bounds one bucket.
	// A claim rewrites its whole bucket (about 7.6k gas per key on chain),
	// so buckets stay small: see the shard depths in store.gno.
	// Keys are chosen by the creator, so they could be ground into one bucket;
	// this cap is about twice the expected size at each depth.
	// Revoked keys keep their place, so it bounds every key a bucket receives over the campaign's lifetime.
	maxBucketKeys = 256

	// blankAddress pads a claim record field by slicing; it is addressLength spaces.
	blankAddress = "                                        "
	// blankRecord is an unclaimed claim record, recordLength spaces.
	blankRecord = blankAddress + blankAddress + "          "

	flagOpen    = '0'
	flagClaimed = '1'
	flagRevoked = 'r'
)

// LinkStore holds every campaign's link buckets: <campaign>/<shard> -> linkBucket.
// A sharded campaign keys its buckets by the first hex char of the public key.
type LinkStore struct {
	buckets *bptree.BPTree
}

// newLinkStore returns an empty store.
func newLinkStore() *LinkStore {
	return &LinkStore{buckets: bptree.NewBPTree32()}
}

// bucketKey is the key of the bucket holding publicKey:
// the campaign prefix, followed by the key's first c.ShardDepth chars.
func (s *LinkStore) bucketKey(c *campaign.Campaign, publicKey string) string {
	return decimalKey(c.ID) + keySeparator + publicKey[:c.ShardDepth]
}

// bucketAt returns the bucket stored at key, or nil.
func (s *LinkStore) bucketAt(key string) *linkBucket {
	value := s.buckets.Get(key)
	if value == nil {
		return nil
	}

	bucket, ok := value.(*linkBucket)
	fault.Invariant(ok && bucket != nil, "corrupt link bucket")

	return bucket
}

// lookup returns the bucket of a normalized public key (nil if none yet),
// where the key is or would be inserted, and whether it is stored.
func (s *LinkStore) lookup(c *campaign.Campaign, publicKey string) (*linkBucket, int, bool) {
	bucket := s.bucketAt(s.bucketKey(c, publicKey))
	if bucket == nil {
		return nil, 0, false
	}

	index, found := bucket.find(publicKey)

	return bucket, index, found
}

// errBucketFull is the error for a key whose bucket holds maxBucketKeys.
// Revoked keys count too: they stay in their bucket.
func (s *LinkStore) errBucketFull(c *campaign.Campaign, publicKey string) error {
	limit := strconv.Itoa(maxBucketKeys)
	if c.ShardDepth == 0 {
		return fault.InvalidArgument("this campaign can register at most " + limit +
			" link keys over its lifetime, revoked ones included")
	}

	prefix := publicKey[:c.ShardDepth]

	return fault.InvalidArgument("too many keys starting with " + prefix + ": a campaign registers at most " +
		limit + " link keys per " + strconv.Itoa(c.ShardDepth) +
		"-hex-char prefix over its lifetime, revoked ones included")
}

// Add registers a normalized public key as link number sequence; seal is set in sealed mode only.
func (s *LinkStore) Add(c *campaign.Campaign, publicKey, seal string, sequence int64) error {
	fault.Invariant(len(publicKey) == linkkey.PublicKeyLength, "unnormalized public key")
	fault.Invariant(sequence >= 0 && sequence <= campaign.MaxSequence, "sequence out of range")
	fault.Invariant((seal != "") == c.IsSealed(), "seal does not match the mode")

	key := s.bucketKey(c, publicKey)

	bucket := s.bucketAt(key)
	if bucket == nil {
		bucket = &linkBucket{}
		s.buckets.Set(key, bucket)
	} else if bucket.size() >= maxBucketKeys {
		return s.errBucketFull(c, publicKey)
	}

	return bucket.insert(publicKey, seal, sequence, !c.IsShared())
}

// Get returns the link, or nil when publicKey is not registered.
func (s *LinkStore) Get(c *campaign.Campaign, publicKey string) *campaign.Link {
	if c == nil || len(publicKey) != linkkey.PublicKeyLength {
		return nil
	}

	bucket, index, found := s.lookup(c, publicKey)
	if !found {
		return nil
	}

	return bucket.link(c, index)
}

// locate returns the bucket and index of a registered link.
func (s *LinkStore) locate(c *campaign.Campaign, publicKey string) (*linkBucket, int) {
	fault.Invariant(len(publicKey) == linkkey.PublicKeyLength, "unnormalized public key")

	bucket, index, found := s.lookup(c, publicKey)
	fault.Invariant(found, "link disappeared")

	return bucket, index
}

// MarkClaimed records the claim of an open single-use link;
// the recipient, keeper, time and amount come from link.
func (s *LinkStore) MarkClaimed(c *campaign.Campaign, link *campaign.Link) {
	if link == nil || c.IsShared() {
		fault.Fail(fault.CodeInvariant, "only single-use links are marked claimed")
	}

	bucket, index := s.locate(c, link.PublicKey)
	bucket.writeClaim(index, link)
}

// MarkRevoked disables an open link.
func (s *LinkStore) MarkRevoked(c *campaign.Campaign, publicKey string) {
	bucket, index := s.locate(c, publicKey)
	fault.Invariant(bucket.flags[index] == flagOpen, "link state mismatch")
	bucket.setFlag(index, flagRevoked)
}

// Iterate visits a campaign's links in public key order,
// starting after the normalized key after ("" for the first).
// visit returns true to stop.
func (s *LinkStore) Iterate(c *campaign.Campaign, after string, visit func(link *campaign.Link) bool) {
	if c == nil || visit == nil {
		return
	}

	id := decimalKey(c.ID)

	start := id + keySeparator
	if after != "" {
		start += after[:c.ShardDepth]
	}

	s.buckets.Iterate(start, id+"0", func(_ string, value any) bool {
		bucket, ok := value.(*linkBucket)
		fault.Invariant(ok && bucket != nil, "corrupt link bucket")

		index, found := bucket.find(after)
		if found {
			index++
		}

		for ; index < bucket.size(); index++ {
			if visit(bucket.link(c, index)) {
				return true
			}
		}

		return false
	})
}

// reshard moves a campaign's links from the buckets of depth from
// into the buckets of the campaign's (deeper) c.ShardDepth.
// The buckets are visited in key order and each is sorted,
// so keys sharing a new prefix are contiguous: each target is filled in one run and stays sorted.
func (s *LinkStore) reshard(c *campaign.Campaign, from int) {
	fault.Invariant(c.ShardDepth > from, "reshard to a shallower depth")

	id := decimalKey(c.ID)

	var keys []string
	var sources []*linkBucket

	s.buckets.Iterate(id+keySeparator, id+"0", func(key string, value any) bool {
		source, ok := value.(*linkBucket)
		fault.Invariant(ok && source != nil, "corrupt link bucket")
		fault.Invariant(len(key)-len(id)-len(keySeparator) == from, "bucket of another depth")
		source.checkColumns()

		keys = append(keys, key)
		sources = append(sources, source)

		return false
	})

	for _, key := range keys {
		s.buckets.Remove(key)
	}

	var target *linkBucket

	for _, source := range sources {
		for index := 0; index < source.size(); index++ {
			publicKey := source.key(index)
			if target == nil || target.key(0)[:c.ShardDepth] != publicKey[:c.ShardDepth] {
				target = &linkBucket{}
				s.buckets.Set(s.bucketKey(c, publicKey), target)
			}

			target.appendFrom(source, index)
		}
	}
}

// linkBucket packs link keys into strings instead of one tree entry per link:
// an entry and its value object cost over 1KB of storage deposit, a packed key about 65 bytes.
// All columns are aligned with keys:
//
//   - keys: sorted concatenation of public keys.
//   - flags: one byte per key: '0' open, '1' claimed, 'r' revoked.
//   - sequences: sequenceLength hex chars per key, the registration number,
//     which locates the message card.
//   - seals: sealed mode only, linkkey.SealLength hex chars per key.
//   - amounts: sealed mode only, amountLength hex chars per key:
//     zero until claimed, then the amount paid (written in place).
//   - records: single-use links only, one recordLength claim slot per key,
//     allocated blank at registration so the creator pays its deposit
//     and a claim overwrites it in place.
type linkBucket struct {
	keys      string
	flags     string
	sequences string
	seals     string
	amounts   string
	records   string
}

// size is the number of keys.
func (b *linkBucket) size() int {
	return len(b.keys) / linkkey.PublicKeyLength
}

// key is the public key at index.
func (b *linkBucket) key(index int) string {
	return b.keys[index*linkkey.PublicKeyLength : (index+1)*linkkey.PublicKeyLength]
}

// find returns where publicKey is (or would be inserted) and whether it is stored,
// by binary search over the sorted keys.
func (b *linkBucket) find(publicKey string) (int, bool) {
	low, high := 0, b.size()
	for low < high {
		middle := (low + high) / 2
		if b.key(middle) < publicKey {
			low = middle + 1
		} else {
			high = middle
		}
	}

	return low, low < b.size() && b.key(low) == publicKey
}

// encodeNumber writes value as width lowercase hex chars (width <= 16).
func (b *linkBucket) encodeNumber(value int64, width int) string {
	fault.Invariant(value >= 0, "negative stored number")

	encoded := strconv.FormatInt(value, 16)
	fault.Invariant(len(encoded) <= width, "stored number too wide")

	return zeros[:width-len(encoded)] + encoded
}

// decodeNumber reads a non-negative hex number of exactly width chars.
func (b *linkBucket) decodeNumber(text string, width int) int64 {
	fault.Invariant(len(text) == width, "corrupt stored number")

	value, err := strconv.ParseInt(text, 16, 64)
	fault.Invariant(err == nil && value >= 0, "corrupt stored number")

	return value
}

// checkColumns panics unless every column is aligned with Keys.
func (b *linkBucket) checkColumns() {
	size := b.size()
	fault.Invariant(len(b.keys) == size*linkkey.PublicKeyLength, "corrupt link keys")
	fault.Invariant(len(b.flags) == size && len(b.sequences) == size*sequenceLength, "corrupt link bucket")
	fault.Invariant(b.seals == "" || len(b.seals) == size*linkkey.SealLength, "corrupt link seals")
	fault.Invariant(len(b.amounts) == len(b.seals)/linkkey.SealLength*amountLength, "corrupt link amounts")
	fault.Invariant(b.records == "" || len(b.records) == size*recordLength, "corrupt link records")
}

// insert adds a key in order with its columns.
// The caller bounds the bucket size.
func (b *linkBucket) insert(publicKey, seal string, sequence int64, withRecord bool) error {
	index, found := b.find(publicKey)
	if found {
		return fault.InvalidArgument("duplicate public key " + publicKey)
	}

	fault.Invariant(seal == "" || len(seal) == linkkey.SealLength, "bad seal width")
	fault.Invariant((seal != "") == (b.seals != "") || b.size() == 0, "seal column mismatch")
	fault.Invariant(withRecord == (b.records != "") || b.size() == 0, "record column mismatch")

	encodedSequence := b.encodeNumber(sequence, sequenceLength)
	keyOffset := index * linkkey.PublicKeyLength
	sequenceOffset := index * sequenceLength
	b.keys = b.keys[:keyOffset] + publicKey + b.keys[keyOffset:]
	b.flags = b.flags[:index] + string(rune(flagOpen)) + b.flags[index:]
	b.sequences = b.sequences[:sequenceOffset] + encodedSequence + b.sequences[sequenceOffset:]

	if seal != "" {
		amountOffset := index * amountLength
		sealOffset := index * linkkey.SealLength
		b.amounts = b.amounts[:amountOffset] + zeros[:amountLength] + b.amounts[amountOffset:]
		b.seals = b.seals[:sealOffset] + seal + b.seals[sealOffset:]
	}

	if withRecord {
		recordOffset := index * recordLength
		b.records = b.records[:recordOffset] + blankRecord + b.records[recordOffset:]
	}

	b.checkColumns()

	return nil
}

// setFlag overwrites the flag at index.
func (b *linkBucket) setFlag(index int, flag byte) {
	b.flags = b.flags[:index] + string(rune(flag)) + b.flags[index+1:]
}

// link decodes the link at index.
func (b *linkBucket) link(c *campaign.Campaign, index int) *campaign.Link {
	fault.Invariant(index >= 0 && index < b.size(), "link index out of range")

	seal, amount := "", c.AmountPerClaim
	if b.seals != "" {
		seal = b.seals[index*linkkey.SealLength : (index+1)*linkkey.SealLength]
		amount = b.decodeNumber(b.amounts[index*amountLength:(index+1)*amountLength], amountLength)
	}

	// Storage rebuilds the stored view; later changes use Link's methods.
	link := &campaign.Link{
		PublicKey: b.key(index),
		Amount:    amount,
		Seal:      seal,
		Sequence:  b.decodeNumber(b.sequences[index*sequenceLength:(index+1)*sequenceLength], sequenceLength),
	}

	switch b.flags[index] {
	case flagOpen:
	case flagRevoked:
		link.MarkRevoked()
	case flagClaimed:
		b.decodeRecord(index, link)
	default:
		fault.Invariant(false, "corrupt link flag")
	}

	return link
}

// decodeRecord fills link's claim fields from its claim record.
func (b *linkBucket) decodeRecord(index int, link *campaign.Link) {
	fault.Invariant(len(b.records) >= (index+1)*recordLength, "missing claim record")

	record := b.records[index*recordLength : (index+1)*recordLength]
	claimedAt, err := strconv.ParseInt(strings.TrimSpace(record[2*addressLength:]), 10, 64)
	fault.Invariant(err == nil && claimedAt >= 0, "corrupt claim time")

	recipient := address(strings.TrimSpace(record[:addressLength]))
	keeper := address(strings.TrimSpace(record[addressLength : 2*addressLength]))
	link.RecordClaim(recipient, keeper, claimedAt, link.Amount)
	link.MarkClaimed()
}

// writeClaim marks the open link at index claimed by link's claim fields.
func (b *linkBucket) writeClaim(index int, link *campaign.Link) {
	recipient := link.Recipient.String()
	keeper := link.Keeper.String()

	fault.Invariant(b.flags[index] == flagOpen, "link state mismatch")
	fault.Invariant(len(recipient) <= addressLength, "recipient address too long")
	fault.Invariant(len(keeper) <= addressLength, "keeper address too long")
	fault.Invariant(link.ClaimedAt >= 0 && link.Amount >= 0, "negative claim fields")

	fault.Invariant(len(b.records) >= (index+1)*recordLength, "claim record does not fit its slot")

	claimedAt := strconv.FormatInt(link.ClaimedAt, 10)
	fault.Invariant(len(claimedAt) <= claimTimeLength, "claim time too large")

	record := recipient + blankAddress[len(recipient):] +
		keeper + blankAddress[len(keeper):] +
		claimedAt + blankAddress[len(claimedAt):claimTimeLength]

	b.setFlag(index, flagClaimed)
	b.records = b.records[:index*recordLength] + record + b.records[(index+1)*recordLength:]

	if b.amounts != "" {
		b.amounts = b.amounts[:index*amountLength] + b.encodeNumber(link.Amount, amountLength) +
			b.amounts[(index+1)*amountLength:]
	}
}

// appendFrom copies the link at index of source to the end of b.
func (b *linkBucket) appendFrom(source *linkBucket, index int) {
	b.keys += source.key(index)
	b.flags += source.flags[index : index+1]
	b.sequences += source.sequences[index*sequenceLength : (index+1)*sequenceLength]

	if source.seals != "" {
		b.seals += source.seals[index*linkkey.SealLength : (index+1)*linkkey.SealLength]
		b.amounts += source.amounts[index*amountLength : (index+1)*amountLength]
	}

	if source.records != "" {
		b.records += source.records[index*recordLength : (index+1)*recordLength]
	}
}
