// Package chit holds Chit payment channels. An agent's owner locks ugnot in a
// channel for one provider; the agent then pays each API call with a signed
// receipt off-chain, and the provider collects the latest receipt with one
// Settle. The realm is the only holder of the funds.
package chit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"time"

	receipt "gno.land/p/g1chqgyh0n3ah0u2z3nm6j2v26373evnwtsffhf4/chit/v1"
)

const (
	// Denom is the only coin a channel holds.
	Denom = "ugnot"
	// MaxChannelLife caps how far ahead a channel may expire, in seconds.
	// It catches milliseconds passed as seconds.
	MaxChannelLife = 365 * 24 * 60 * 60
	// MinChannelLife catches an expiry that leaves the agent no time to pay.
	MinChannelLife = 2 * 60 * 60
)

var (
	ErrNotUserCall    = errors.New("chit: call the realm directly, not through another realm or a run script")
	ErrBadDeposit     = errors.New("chit: send exactly one positive ugnot amount")
	ErrBadExpiry      = errors.New("chit: expiry must be between 2 hours and 365 days from now")
	ErrBadSplits      = errors.New("chit: splits must read g1...:bps,g1...:bps")
	ErrSelfReceiver   = errors.New("chit: the realm cannot be a receiver")
	ErrUnknownChannel = errors.New("chit: unknown channel")
	ErrNoMoreIDs      = errors.New("chit: channel IDs exhausted")
	ErrNotOwner       = errors.New("chit: only the channel owner can do this")
	ErrPastDeadline   = errors.New("chit: channel is past its settle deadline")
	ErrBeforeDeadline = errors.New("chit: channel is still settleable")
	ErrAlreadyClosed  = errors.New("chit: channel already closed")
	ErrChannelEnded   = errors.New("chit: channel already ended")
)

// OpenChannel locks the ugnot sent with the call in a new channel. pubKey is
// the agent's temporary receipt key, splits names who gets paid and their
// shares ("g1...:10000" for one receiver), and expiresAt is a unix time.
// The caller, or the owner of the session key that signs, owns the channel.
func OpenChannel(cur realm, pubKey [receipt.PubKeySize]byte, splits string, expiresAt int64) uint64 {
	// the deposit counts only if the coins were sent to this realm, not to one aliasing it
	runtime.AssertOriginCall()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUserCall)
	}
	return openChannel(cur.Address(), prev.Address(), unsafe.OriginSend(), pubKey, splits, expiresAt)
}

// openChannel validates and stores a channel owned by owner and funded with
// sent, which OpenChannel has already checked was paid to self, this realm.
func openChannel(self, owner address, sent chain.Coins, pubKey [receipt.PubKeySize]byte, splits string, expiresAt int64) uint64 {
	capacity := deposit(sent)

	if err := receipt.ValidatePubKey(pubKey[:]); err != nil {
		panic(err)
	}
	parsed := parseSplits(splits, self)

	now := time.Now().Unix()
	if expiresAt < now || expiresAt-now < MinChannelLife || expiresAt-now > MaxChannelLife {
		panic(ErrBadExpiry)
	}

	id := nextID()
	ch := &Channel{
		ID:        id,
		Owner:     owner,
		PubKey:    pubKey,
		Splits:    parsed,
		Capacity:  capacity,
		ExpiresAt: expiresAt,
	}
	channels.Set(idKey(id), ch)
	byOwner.Set(ownerKey(ch.Owner, id), id)

	chain.Emit("ChannelOpened",
		"id", strconv.FormatUint(id, 10),
		"owner", string(ch.Owner),
		"capacity", strconv.FormatInt(capacity, 10),
		"expiresAt", strconv.FormatInt(expiresAt, 10),
	)
	return id
}

// Settle pays the receivers what the receipt for cumulative adds to what the
// channel already paid. Anyone may submit it: the coins only go to the
// receivers fixed when the channel opened. It works until DisputeWindow after
// the channel ends, so a provider is paid even after a close or the expiry.
func Settle(cur realm, id uint64, cumulative int64, sig [receipt.SignatureSize]byte) {
	ch := getChannel(id)
	if time.Now().Unix() >= ch.Deadline() {
		panic(ErrPastDeadline)
	}
	payReceivers(cur, ch, collect(cur, ch, cumulative, sig))
}

// Close ends a channel and, in the same call, pays the receivers the agent's
// latest receipt (cumulative and sig) if it adds to what was settled; with
// nothing to add, pass the settled total and any sig. Receipts carry no time,
// so Settle still pays any valid receipt, even one signed after the close,
// until DisputeWindow after it: the agent must stop signing when it closes.
// The owner reclaims the rest after that.
func Close(cur realm, id uint64, cumulative int64, sig [receipt.SignatureSize]byte) {
	ch := getChannel(id)
	mustOwn(cur, ch)
	if ch.ClosedAt != 0 {
		panic(ErrAlreadyClosed)
	}
	now := time.Now().Unix()
	if now >= ch.End() {
		panic(ErrChannelEnded)
	}
	// the receipt is checked before anything changes
	var parts []int64
	if cumulative > ch.Settled {
		parts = collect(cur, ch, cumulative, sig)
	}
	ch.ClosedAt = now
	payReceivers(cur, ch, parts)

	chain.Emit("ChannelClosed",
		"id", strconv.FormatUint(id, 10),
		"deadline", strconv.FormatInt(ch.Deadline(), 10),
	)
}

// Reclaim, once the channel can no longer be settled, first pays the
// receivers the agent's latest receipt if it adds to what was settled (so a
// provider that was offline still gets paid), then returns the rest to the
// owner and deletes the channel.
func Reclaim(cur realm, id uint64, cumulative int64, sig [receipt.SignatureSize]byte) {
	ch := getChannel(id)
	mustOwn(cur, ch)
	if time.Now().Unix() < ch.Deadline() {
		panic(ErrBeforeDeadline)
	}
	var parts []int64
	if cumulative > ch.Settled {
		parts = collect(cur, ch, cumulative, sig)
	}
	rest := ch.Capacity - ch.Settled

	channels.Remove(idKey(id))
	byOwner.Remove(ownerKey(ch.Owner, id))

	payReceivers(cur, ch, parts)
	if rest > 0 {
		bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bnk.SendCoins(cur.Address(), ch.Owner, chain.Coins{{Denom, rest}})
	}

	chain.Emit("ChannelReclaimed",
		"id", strconv.FormatUint(id, 10),
		"returned", strconv.FormatInt(rest, 10),
	)
}

// collect checks the channel key's receipt for cumulative, records it as paid
// and returns each receiver's part; the caller sends them with payReceivers.
func collect(cur realm, ch *Channel, cumulative int64, sig [receipt.SignatureSize]byte) []int64 {
	err := receipt.VerifyReceipt(ch.PubKey[:], runtime.ChainID(), cur.PkgPath(), ch.ID, cumulative, sig[:])
	if err != nil {
		panic(err)
	}
	amount, err := receipt.Payable(cumulative, ch.Settled, ch.Capacity)
	if err != nil {
		panic(err)
	}
	parts, err := receipt.Distribute(amount, ch.Splits)
	if err != nil {
		panic(err)
	}
	ch.Settled = cumulative

	chain.Emit("ChannelSettled",
		"id", strconv.FormatUint(ch.ID, 10),
		"amount", strconv.FormatInt(amount, 10),
		"settled", strconv.FormatInt(ch.Settled, 10),
	)
	return parts
}

// payReceivers sends each receiver its part; parts is nil when nothing is owed.
func payReceivers(cur realm, ch *Channel, parts []int64) {
	if len(parts) == 0 {
		return
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i, s := range ch.Splits {
		if parts[i] > 0 {
			bnk.SendCoins(cur.Address(), s.Receiver, chain.Coins{{Denom, parts[i]}})
		}
	}
}

func mustOwn(cur realm, ch *Channel) {
	if cur.Previous().Address() != ch.Owner {
		panic(ErrNotOwner)
	}
}

// deposit returns the ugnot amount of sent, which must be one positive coin.
func deposit(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic(ErrBadDeposit)
	}
	return sent[0].Amount
}
