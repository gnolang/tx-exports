package coo

import (
	"strconv"
	"strings"

	"gno.land/p/nym-pigeon999/rc0/coo/campaign/v0"
	"gno.land/p/nym-pigeon999/rc0/coo/fault/v0"
	"gno.land/p/nt/bptree/v0"
)

// Message cards and storage refunds.
//
// Every link carries a message card:
// the campaign's message encrypted by the client for that link's holder,
// padded to exactly CardLength chars so its size reveals nothing.
// It is stored uninterpreted.
//
// The card is also how a claim is paid for.
// The creator stores it (and pays its storage deposit) with AddLinks;
// a claim deletes it, and the VM refunds the freed deposit to the transaction signer:
// the keeper that submits the claim, or the recipient when it claims directly.
// Revoking deletes the card too (the refund goes back to the creator).
// Closing deletes nothing; Purge deletes everything left afterwards
// (only the creator may purge, so the refund goes back to the creator).
//
// A shared link has one card, read by every recipient.
// Instead, each of its MaxClaims gifts gets a blank claim slot of CardLength bytes
// at creation (or top-up); each claim deletes one slot.
//
// Cards and slots are packed cardGroupSize per tree entry:
// an entry and its value object cost over 1KB of deposit on their own,
// and a big entry would make every claim rewrite it.

const (
	cardGroupSize = 16
	cardPresent   = '1'
	cardAbsent    = '0'
	// emptyPresence is the presence column of a group without cards, cardGroupSize times cardAbsent.
	emptyPresence = "0000000000000000"
)

// cardGroup holds the cards of links group*16 .. group*16+15.
type cardGroup struct {
	present string // one byte per slot: '1' card stored, '0' none
	cards   string // the stored cards in slot order, CardLength chars each
}

// slotGroup holds the unclaimed claim slots of shared gifts group*16 .. group*16+15:
// blank bytes, deleted one slot per claim.
type slotGroup struct {
	padding string
}

// cardOffset is where slot's card starts in g.cards.
func (g *cardGroup) cardOffset(slot, cardLength int) int {
	return strings.Count(g.present[:slot], string(rune(cardPresent))) * cardLength
}

// setPresence overwrites the presence flag of slot.
func (g *cardGroup) setPresence(slot int, flag byte) {
	g.present = g.present[:slot] + string(rune(flag)) + g.present[slot+1:]
}

// CardStore holds message cards (<campaign>/<group> -> cardGroup)
// and the claim slots of shared gifts (<campaign>/<group> -> slotGroup).
type CardStore struct {
	cards *bptree.BPTree
	slots *bptree.BPTree
}

// newCardStore returns an empty store.
func newCardStore() *CardStore {
	return &CardStore{cards: bptree.NewBPTree32(), slots: bptree.NewBPTree32()}
}

// groupKey is the key of the group holding card (or slot) index:
// <campaign>/<index/cardGroupSize as sequenceLength hex chars>.
func (s *CardStore) groupKey(c *campaign.Campaign, index int64) string {
	fault.Invariant(index >= 0 && index <= campaign.MaxSequence, "card index out of range")

	group := strconv.FormatInt(index/cardGroupSize, 16)

	return decimalKey(c.ID) + keySeparator + zeros[len(group):sequenceLength] + group
}

// group returns the card group of link sequence, or nil.
func (s *CardStore) group(c *campaign.Campaign, sequence int64) *cardGroup {
	value := s.cards.Get(s.groupKey(c, sequence))
	if value == nil {
		return nil
	}

	group, ok := value.(*cardGroup)
	fault.Invariant(ok && group != nil && len(group.present) == cardGroupSize, "corrupt card group")

	return group
}

// Put stores the card of link sequence.
// card must be exactly CardLength chars; a campaign without cards stores nothing.
func (s *CardStore) Put(c *campaign.Campaign, sequence int64, card string) {
	if c.CardLength == 0 {
		fault.Invariant(card == "", "card on a campaign without cards")

		return
	}

	fault.Invariant(len(card) == c.CardLength, "card length mismatch")
	fault.Invariant(sequence >= 0 && sequence <= campaign.MaxSequence, "sequence out of range")

	group := s.group(c, sequence)
	if group == nil {
		group = &cardGroup{present: emptyPresence}
		s.cards.Set(s.groupKey(c, sequence), group)
	}

	slot := int(sequence % cardGroupSize)
	fault.Invariant(group.present[slot] != cardPresent, "card slot taken")

	offset := group.cardOffset(slot, c.CardLength)
	group.cards = group.cards[:offset] + card + group.cards[offset:]
	group.setPresence(slot, cardPresent)
}

// Get returns the stored card of link sequence ("" if none).
func (s *CardStore) Get(c *campaign.Campaign, sequence int64) string {
	if c == nil || c.CardLength == 0 || sequence < 0 || sequence > campaign.MaxSequence {
		return ""
	}

	group := s.group(c, sequence)
	slot := int(sequence % cardGroupSize)

	if group == nil || group.present[slot] != cardPresent {
		return ""
	}

	offset := group.cardOffset(slot, c.CardLength)
	fault.Invariant(offset+c.CardLength <= len(group.cards), "corrupt card group")

	return group.cards[offset : offset+c.CardLength]
}

// Drop deletes and returns the card of link sequence ("" if none).
// The group node goes too once it is empty.
func (s *CardStore) Drop(c *campaign.Campaign, sequence int64) string {
	card := s.Get(c, sequence)
	if card == "" {
		return ""
	}

	group := s.group(c, sequence)
	slot := int(sequence % cardGroupSize)

	if len(group.cards) == c.CardLength {
		// The last card: drop the node instead of rewriting it.
		s.cards.Remove(s.groupKey(c, sequence))

		return card
	}

	offset := group.cardOffset(slot, c.CardLength)
	group.cards = group.cards[:offset] + group.cards[offset+c.CardLength:]
	group.setPresence(slot, cardAbsent)

	return card
}

// AddSlots creates the claim slots of shared gifts from .. to-1.
func (s *CardStore) AddSlots(c *campaign.Campaign, from, to int64) {
	if c.CardLength == 0 || !c.IsShared() || from >= to {
		return
	}

	fault.Invariant(from >= 0 && to <= campaign.MaxLinksPerCampaign, "slot range out of bounds")

	for group := from / cardGroupSize; group <= (to-1)/cardGroupSize; group++ {
		low := group * cardGroupSize
		if low < from {
			low = from
		}

		high := (group + 1) * cardGroupSize
		if high > to {
			high = to
		}

		key := s.groupKey(c, group*cardGroupSize)

		slots := s.slotGroupAt(key)
		if slots == nil {
			slots = &slotGroup{}
			s.slots.Set(key, slots)
		}

		slots.padding += strings.Repeat(string(rune(cardAbsent)), int(high-low)*c.CardLength)
	}
}

// TakeSlot deletes the claim slot of shared gift index.
func (s *CardStore) TakeSlot(c *campaign.Campaign, index int64) {
	if c.CardLength == 0 {
		return
	}

	key := s.groupKey(c, index)

	slots := s.slotGroupAt(key)
	fault.Invariant(slots != nil, "missing claim slot")
	fault.Invariant(len(slots.padding) >= c.CardLength, "corrupt slot group")

	if len(slots.padding) == c.CardLength {
		s.slots.Remove(key)

		return
	}

	slots.padding = slots.padding[c.CardLength:]
}

// slotGroupAt returns the slot group stored at key, or nil.
func (s *CardStore) slotGroupAt(key string) *slotGroup {
	value := s.slots.Get(key)
	if value == nil {
		return nil
	}

	slots, ok := value.(*slotGroup)
	fault.Invariant(ok && slots != nil, "corrupt slot group")

	return slots
}
