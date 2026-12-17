package security_bounties

import (
	"chain"
	"strconv"
)

// AddBounty creates an unpaid bounty and returns its monotonic ID. Only a
// moderator may call it. The address is normalized, validated against username
// bindings, and recorded in the v1 rollback copy even when an upgrade forwards
// the write to the active implementation.
func AddBounty(cur realm, ref, title, link, notes, recipientName string, recipientAddr address, amount chain.Coins) int64 {
	if err := requireModerator(0, cur); err != nil {
		panic(err.Error())
	}
	rec := newBounty(ref, title, link, notes, recipientName, recipientAddr, amount)
	rec.id = nextBountyID
	if upgraded != nil {
		id, err := upgraded.AddBounty(0, cur, ref, title, link, notes, recipientName, rec.recipientAddr, cloneCoins(rec.amount))
		if err != nil {
			panic(err.Error())
		}
		if id < nextBountyID {
			panic("upgrade reused a bounty ID")
		}
		rec.id = id
	}
	nextBountyID = rec.id + 1
	bounties.Set(idKey(rec.id), rec)
	unpaidIndex.add(rec)
	emitAmount("BountyAdded", rec.amount, "id", strconv.FormatInt(rec.id, 10), "recipient", rec.recipientAddr.String())
	return rec.id
}

func newBounty(ref, title, link, notes, recipientName string, recipientAddr address, amount chain.Coins) *bountyRecord {
	if err := validateBountyFields(ref, title, link, notes, recipientName); err != nil {
		panic(err.Error())
	}
	addr, err := recipientAddress(recipientName, recipientAddr)
	if err != nil {
		panic(err.Error())
	}
	coins, err := copyValidatedCoins(amount)
	if err != nil {
		panic(err.Error())
	}
	return &bountyRecord{
		ref: ref, title: title, link: link, notes: notes,
		recipientName: recipientName, recipientAddr: addr, amount: coins,
	}
}

func mutableBounty(id int64) *bountyRecord {
	rec := getBountyRec(id)
	if rec == nil {
		panic("bounty not found")
	}
	if rec.paid {
		panic("paid bounties are immutable")
	}
	return rec
}

// UpdateBounty replaces every editable field of an unpaid bounty. Only a
// moderator may call it. A paid bounty is immutable, recipient addresses are
// normalized and checked against username bindings, and the v1 rollback copy
// is updated even when an upgrade is active.
func UpdateBounty(cur realm, id int64, ref, title, link, notes, recipientName string, recipientAddr address, amount chain.Coins) {
	if err := requireModerator(0, cur); err != nil {
		panic(err.Error())
	}
	old := mutableBounty(id)
	rec := newBounty(ref, title, link, notes, recipientName, recipientAddr, amount)
	rec.id = id
	if upgraded != nil {
		if err := upgraded.UpdateBounty(0, cur, id, ref, title, link, notes, recipientName, rec.recipientAddr, cloneCoins(rec.amount)); err != nil {
			panic(err.Error())
		}
	}
	unpaidIndex.remove(old)
	bounties.Set(idKey(id), rec)
	unpaidIndex.add(rec)
	emitAmount("BountyUpdated", rec.amount, "id", strconv.FormatInt(id, 10), "recipient", rec.recipientAddr.String())
}

// RemoveBounty removes an unpaid bounty and its status index entry. Only a
// moderator may call it. Paid bounties are immutable and cannot be removed;
// the v1 rollback copy is updated even when an upgrade is active.
func RemoveBounty(cur realm, id int64) {
	if err := requireModerator(0, cur); err != nil {
		panic(err.Error())
	}
	rec := mutableBounty(id)
	if upgraded != nil {
		if err := upgraded.RemoveBounty(0, cur, id); err != nil {
			panic(err.Error())
		}
	}
	unpaidIndex.remove(rec)
	bounties.Remove(idKey(id))
	chain.Emit("BountyRemoved", "id", strconv.FormatInt(id, 10))
}

// SetOutline replaces the moderator-editable program outline. Only a
// moderator may call it, the new outline is length-capped, and the v1 rollback
// copy is updated even when an upgrade is active.
func SetOutline(cur realm, newOutline string) {
	if err := requireModerator(0, cur); err != nil {
		panic(err.Error())
	}
	if len(newOutline) > maxOutlineLen {
		panic("outline is too long")
	}
	if upgraded != nil {
		if err := upgraded.SetOutline(0, cur, newOutline); err != nil {
			panic(err.Error())
		}
	}
	outline = newOutline
	chain.Emit("OutlineUpdated", "length", strconv.Itoa(len(newOutline)))
}

// Preserve the usual amount attribute. If the coin set exceeds the chain's
// 4096-byte attribute limit, each half (at most eight coins) fits on its own.
func emitAmount(event string, coins chain.Coins, attrs ...string) {
	amount := coins.String()
	if len(amount) <= 4096 {
		attrs = append(attrs, "amount", amount)
	} else {
		mid := len(coins) / 2
		attrs = append(attrs, "amount_1", coins[:mid].String(), "amount_2", coins[mid:].String())
	}
	chain.Emit(event, attrs...)
}
