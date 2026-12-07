package coo

import (
	"strings"

	"gno.land/p/nym-pigeon999/rc1/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc1/coo/fault/v0"
	"gno.land/p/nt/bptree/v0"
)

// bech32Alphabet orders the chars of a bech32 checksum.
// A sharded campaign keeps one claimant set per char: an address goes to the set of its last char.
// A shared claim rewrites its set, so 32 sets keep each one near 300 addresses at the 10k gift limit.
const bech32Alphabet = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

// addressSet is a packed sorted set of addresses.
// Its nodes are created with the campaign (prepare), so the node deposit is the creator's;
// a claim only adds addressLength bytes.
type addressSet struct {
	addresses string
}

// size is the number of addresses.
func (a *addressSet) size() int {
	return len(a.addresses) / addressLength
}

// at is the address at index.
func (a *addressSet) at(index int) string {
	return a.addresses[index*addressLength : (index+1)*addressLength]
}

// find returns where account is (or would be inserted) and whether it is stored,
// by binary search over the sorted addresses.
func (a *addressSet) find(account string) (int, bool) {
	low, high := 0, a.size()
	for low < high {
		middle := (low + high) / 2
		if a.at(middle) < account {
			low = middle + 1
		} else {
			high = middle
		}
	}

	return low, low < a.size() && a.at(low) == account
}

// insert adds account and reports whether it was new.
func (a *addressSet) insert(account string) bool {
	index, found := a.find(account)
	if found {
		return false
	}

	offset := index * addressLength
	a.addresses = a.addresses[:offset] + account + a.addresses[offset:]

	return true
}

// ClaimantStore records who claimed from shared campaigns: <campaign>/<shard> -> addressSet.
type ClaimantStore struct {
	sets *bptree.BPTree
}

// newClaimantStore returns an empty store.
func newClaimantStore() *ClaimantStore {
	return &ClaimantStore{sets: bptree.NewBPTree32()}
}

// shardOf is the shard of an address in a sharded campaign:
// the position of its last (checksum) char in bech32Alphabet.
func (s *ClaimantStore) shardOf(account string) int {
	fault.Invariant(account != "", "empty address")

	position := strings.IndexByte(bech32Alphabet, account[len(account)-1])
	if position < 0 {
		position = 0
	}

	return position
}

// setKey is the key of shard's set (a position in bech32Alphabet):
// the campaign prefix, followed by the shard's char when the campaign is sharded.
func (s *ClaimantStore) setKey(c *campaign.Campaign, shard int) string {
	prefix := decimalKey(c.ID) + keySeparator
	if c.ShardDepth == 0 {
		return prefix
	}

	return prefix + bech32Alphabet[shard:shard+1]
}

// set returns the address set stored at key, or nil.
func (s *ClaimantStore) set(key string) *addressSet {
	value := s.sets.Get(key)
	if value == nil {
		return nil
	}

	set, ok := value.(*addressSet)
	fault.Invariant(ok && set != nil, "corrupt claimant set")

	return set
}

// prepare creates the empty set nodes of a shared campaign.
func (s *ClaimantStore) prepare(c *campaign.Campaign) {
	if !c.IsShared() {
		return
	}

	shardCount := 1
	if c.ShardDepth > 0 {
		shardCount = len(bech32Alphabet)
	}

	for shard := 0; shard < shardCount; shard++ {
		key := s.setKey(c, shard)
		if !s.sets.Has(key) {
			s.sets.Set(key, &addressSet{})
		}
	}
}

// Has reports whether account claimed from the shared campaign.
func (s *ClaimantStore) Has(c *campaign.Campaign, account address) bool {
	text := account.String()
	if c == nil || !c.IsShared() || len(text) != addressLength {
		return false
	}

	set := s.set(s.setKey(c, s.shardOf(text)))
	if set == nil {
		return false
	}

	_, found := set.find(text)

	return found
}

// Add records account as a claimant of the shared campaign.
func (s *ClaimantStore) Add(c *campaign.Campaign, account address) error {
	if !c.IsShared() {
		return fault.InvalidArgument("claimants are tracked for shared campaigns only")
	}

	text := account.String()
	if len(text) != addressLength {
		return fault.InvalidArgument("invalid claimant address")
	}

	if err := campaign.ValidateAddress(account, "claimant"); err != nil {
		return err
	}

	key := s.setKey(c, s.shardOf(text))

	set := s.set(key)
	if set == nil {
		set = &addressSet{}
		s.sets.Set(key, set)
	}

	if !set.insert(text) {
		return fault.AlreadyClaimed("this address already claimed from the shared link")
	}

	return nil
}

// reshard moves the unsharded set into per-shard sets (c.ShardDepth must already be positive).
// Deeper link shards leave the claimant sets as they are.
// The source is sorted, so each shard stays sorted.
func (s *ClaimantStore) reshard(c *campaign.Campaign) {
	fault.Invariant(c.ShardDepth > 0, "reshard of an unsharded campaign")

	if value, removed := s.sets.Remove(decimalKey(c.ID) + keySeparator); removed {
		source, ok := value.(*addressSet)
		fault.Invariant(ok && source != nil, "corrupt claimant set")

		targets := make([]*addressSet, len(bech32Alphabet))

		for index := 0; index < source.size(); index++ {
			account := source.at(index)
			shard := s.shardOf(account)

			if targets[shard] == nil {
				targets[shard] = &addressSet{}
			}

			targets[shard].addresses += account
		}

		for shard, target := range targets {
			if target != nil {
				s.sets.Set(s.setKey(c, shard), target)
			}
		}
	}

	s.prepare(c)
}
