package phaigo

import (
	"chain"
	"encoding/hex"
	"strconv"

	"gno.land/p/nt/avl/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

// CreateRedPacketNative splits the attached ugnot between up to `slots`
// addresses, one claim each.
//
//   - random=false: every claimer gets amount/slots; amount must divide evenly.
//   - random=true: each claim draws from [minUnit, 2x the remaining average];
//     the last claimer takes what is left.
//
// secretHash is optional: empty means anyone with the packet id can claim.
// requireCommit needs a secretHash, since without a secret there is nothing
// to protect in flight.
func CreateRedPacketNative(cur realm, slots int64, random bool, minUnit int64, secretHash string, memo string, expirySeconds int64, requireCommit bool) uint64 {
	amount := receiveNative(cur)
	return createPacket(cur, nativeAsset(), amount, slots, random, minUnit, secretHash, memo, expirySeconds, requireCommit)
}

// CreateRedPacketGRC20 is CreateRedPacketNative for a registered GRC20. The
// caller must first approve this realm's address for at least amount.
func CreateRedPacketGRC20(cur realm, tokenKey string, amount int64, slots int64, random bool, minUnit int64, secretHash string, memo string, expirySeconds int64, requireCommit bool) uint64 {
	rejectCoins(cur)
	a := grc20Asset(tokenKey)
	minUnit = validatePacketParams(amount, slots, random, minUnit, secretHash, memo, expirySeconds, requireCommit)
	receiveGRC20(cur, tokenKey, amount)
	return createPacket(cur, a, amount, slots, random, minUnit, secretHash, memo, expirySeconds, requireCommit)
}

func validatePacketParams(amount, slots int64, random bool, minUnit int64, secretHash, memo string, expirySeconds int64, requireCommit bool) int64 {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if slots < 1 || slots > MaxPacketSlots {
		panic("slots must be between 1 and 500")
	}
	if secretHash != "" {
		validateSecretHash(secretHash)
	} else if requireCommit {
		panic("commit-reveal needs a secret hash")
	}
	validateMemo(memo)
	validateExpiry(expirySeconds)
	if !random {
		if amount%slots != 0 {
			panic("equal split: amount must be divisible by slots")
		}
		return amount / slots
	}
	if minUnit < 1 {
		minUnit = 1
	}
	reserved, ok := p.SafeMulInt64(slots, minUnit)
	if !ok || amount < reserved {
		panic("amount must cover slots * minUnit")
	}
	return minUnit
}

func createPacket(cur realm, a Asset, amount, slots int64, random bool, minUnit int64, secretHash, memo string, expirySeconds int64, requireCommit bool) uint64 {
	minUnit = validatePacketParams(amount, slots, random, minUnit, secretHash, memo, expirySeconds, requireCommit)
	creator := cur.Previous().Address()
	nextPacketID++
	id := nextPacketID
	t := now()
	seed := p.PacketEntropy("", id, -1, string(creator), height(), t)
	redPackets.Set(padID(id), &RedPacket{
		ID:              id,
		Creator:         creator,
		Asset:           a,
		TotalAmount:     amount,
		RemainingAmount: amount,
		TotalSlots:      slots,
		RemainingSlots:  slots,
		MinUnit:         minUnit,
		Random:          random,
		SecretHash:      secretHash,
		Seed:            hex.EncodeToString(seed[:]),
		Memo:            memo,
		RequireCommit:   requireCommit,
		CreatedAt:       t,
		ExpiresAt:       t + expirySeconds,
		Claimers:        avl.NewTree(),
		ClaimOrder:      avl.NewTree(),
	})
	addLiability(a.Key(), amount)
	indexCreator(creator, KindPacket, id)
	stats.TotalPackets++
	chain.Emit("RedPacketCreated",
		"id", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"asset", a.Key(),
		"amount", strconv.FormatInt(amount, 10),
		"slots", strconv.FormatInt(slots, 10),
	)
	return id
}

// CommitPacketClaim records the caller's commitment
// HashCommitment("packet", id, caller, secret). It does not reserve a slot:
// slots go to whoever reveals first, so committing cannot be used to block
// other claimers.
func CommitPacketClaim(cur realm, packetID uint64, commitHash string) {
	rejectCoins(cur)
	pk := mustPacket(packetID)
	assertPacketOpen(pk)
	if !pk.RequireCommit {
		panic("this packet does not use commit-reveal; call ClaimRedPacket")
	}
	caller := cur.Previous().Address()
	if pk.Claimers.Has(string(caller)) {
		panic("already claimed")
	}
	storeCommit(KindPacket, packetID, caller, commitHash)
	chain.Emit("ClaimCommitted", "kind", KindPacket, "id", strconv.FormatUint(packetID, 10))
}

// ClaimRedPacket pays the caller one share. secret is ignored for packets
// created without a secret hash. Returns the amount paid.
func ClaimRedPacket(cur realm, packetID uint64, secret string) int64 {
	rejectCoins(cur)
	pk := mustPacket(packetID)
	assertPacketOpen(pk)
	caller := cur.Previous().Address()
	if pk.Claimers.Has(string(caller)) {
		panic("already claimed")
	}
	if pk.SecretHash != "" {
		checkSecret(secret, pk.SecretHash)
	}
	if pk.RequireCommit {
		consumeCommit(KindPacket, packetID, caller, secret)
	}

	slot := pk.TotalSlots - pk.RemainingSlots
	var share int64
	if !pk.Random {
		share = pk.TotalAmount / pk.TotalSlots
	} else {
		e := p.PacketEntropy(pk.Seed, packetID, slot, string(caller), height(), now())
		var err error
		share, err = p.ComputePacketShare(pk.RemainingAmount, pk.RemainingSlots, pk.MinUnit, e)
		if err != nil {
			panic(err)
		}
	}

	pk.RemainingAmount -= share
	pk.RemainingSlots--
	pk.Claimers.Set(string(caller), &PacketClaim{Claimer: caller, Amount: share, ClaimedAt: now(), SlotIndex: slot})
	pk.ClaimOrder.Set(padID(uint64(slot)), caller)
	subLiability(pk.Asset.Key(), share)
	recordClaimer(caller)

	pay(cur, pk.Asset, caller, share)
	chain.Emit("RedPacketClaimed",
		"id", strconv.FormatUint(packetID, 10),
		"claimer", string(caller),
		"amount", strconv.FormatInt(share, 10),
		"slot", strconv.FormatInt(slot, 10),
	)
	return share
}

// ReclaimRedPacket returns what is left of an expired packet to its creator.
func ReclaimRedPacket(cur realm, packetID uint64) int64 {
	rejectCoins(cur)
	pk := mustPacket(packetID)
	if cur.Previous().Address() != pk.Creator {
		panic("only the creator can reclaim")
	}
	if pk.Refunded {
		panic("already reclaimed")
	}
	if pk.RemainingAmount == 0 {
		panic("nothing left to reclaim")
	}
	if now() < pk.ExpiresAt {
		panic("packet has not expired")
	}
	amount := pk.RemainingAmount
	pk.RemainingAmount = 0
	pk.Refunded = true
	subLiability(pk.Asset.Key(), amount)

	pay(cur, pk.Asset, pk.Creator, amount)
	chain.Emit("RedPacketRefunded", "id", strconv.FormatUint(packetID, 10), "amount", strconv.FormatInt(amount, 10))
	return amount
}

func assertPacketOpen(pk *RedPacket) {
	if pk.Refunded {
		panic("packet was reclaimed")
	}
	if pk.RemainingSlots == 0 {
		panic("packet is empty")
	}
	if now() >= pk.ExpiresAt {
		panic("packet expired")
	}
}

func packetStatus(pk *RedPacket) string {
	switch {
	case pk.Refunded:
		return "refunded"
	case pk.RemainingSlots == 0:
		return "empty"
	case now() >= pk.ExpiresAt:
		return "expired"
	}
	return "open"
}
