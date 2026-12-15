package chit

import (
	"encoding/base64"
	"strconv"
	"strings"

	receipt "gno.land/p/g1chqgyh0n3ah0u2z3nm6j2v26373evnwtsffhf4/chit/v1"
	"gno.land/p/nt/avl/v0"
)

// Channel holds one agent's prepaid balance with one provider.
type Channel struct {
	ID        uint64
	Owner     address
	PubKey    [receipt.PubKeySize]byte
	Splits    []receipt.Split
	Capacity  int64 // ugnot locked when the channel opened
	Settled   int64 // ugnot already paid to the receivers
	ExpiresAt int64 // unix seconds
	ClosedAt  int64 // unix seconds; 0 while open
}

// End is the moment the channel ends: its close or expiry. Settle still pays
// valid receipts until Deadline.
func (c *Channel) End() int64 {
	return receipt.End(c.ExpiresAt, c.ClosedAt)
}

// Deadline is the moment the channel stops being settleable.
func (c *Channel) Deadline() int64 {
	return receipt.Deadline(c.ExpiresAt, c.ClosedAt)
}

var (
	channels avl.Tree // idKey(id) -> *Channel
	byOwner  avl.Tree // ownerKey(owner, id) -> id
	// lastID only grows and is never released, so a channel ID names one
	// channel for the whole life of the realm and an old receipt never
	// pays out of a newer channel.
	lastID uint64
)

// idKey writes id with a fixed width so the tree keeps numeric order.
func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func ownerKey(owner address, id uint64) string {
	return string(owner) + "/" + idKey(id)
}

// GetChannel reads one channel for providers and agent clients: the receipt
// key (base64, as gnokey passes a [32]byte), the receivers in the form
// OpenChannel takes, and every amount and time in ugnot and unix seconds.
// found is false for an unknown or reclaimed channel. It only reads.
func GetChannel(id uint64) (found bool, owner address, pubKey, splits string, capacity, settled, expiresAt, closedAt, deadline int64) {
	v := channels.Get(idKey(id))
	if v == nil {
		return false, "", "", "", 0, 0, 0, 0, 0
	}
	ch := v.(*Channel)
	return true, ch.Owner, base64.StdEncoding.EncodeToString(ch.PubKey[:]), formatSplits(ch.Splits),
		ch.Capacity, ch.Settled, ch.ExpiresAt, ch.ClosedAt, ch.Deadline()
}

func getChannel(id uint64) *Channel {
	v := channels.Get(idKey(id))
	if v == nil {
		panic(ErrUnknownChannel)
	}
	return v.(*Channel)
}

func nextID() uint64 {
	if lastID == ^uint64(0) {
		panic(ErrNoMoreIDs)
	}
	lastID++
	return lastID
}
