// Package anchor is the anchoring realm of the planned Arobi link with gno.land (design: receipts-spec-v0.md,
// section 4). Anyone may record a 32-byte digest; one digest can commit to any number of Arobi evidence records. Each
// anchor is a receipt in an accumulator whose root a verifier checks offline, so anyone holding the receipt can later
// show that the digest existed by that block without asking Arobi.
//
// Spam costs something: an anchor carries an exact fee, and a caller anchors at most once per MinBlocksBetween blocks.
// Every fee goes straight to Arobi's treasury wallet in the same call (owner, 2026-11-11: "make sure all the money we
// will make and charge and earn in gno goes to this wallet"); the realm holds nothing.
//
// The ArobiVM Playground (a research testnet run by Arobi, https://arobivm.aura-genesis.org) anchors its checkpoint
// digests here: each one commits to a signed playground header, and through its application hash to that chain's
// execution records. First deployed to the Onyx testnet (onyx-1) on 2026-12-01 under the deployer's namespace
// (scripts/deploy-onyx-anchor.sh); test GNOT only.
//
// Copyright (c) 2026 Arobi Technology Alliance, Inc. All rights reserved.
package anchor

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/receipt/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"
	// Fee is the exact ugnot an anchor carries.
	Fee int64 = 1000
	// MinBlocksBetween is how many blocks a caller waits between two anchors.
	MinBlocksBetween int64 = 10
)

// Treasury is Arobi's wallet on gno.land; every fee is sent here as it is paid. Its key is the owner's alone.
const Treasury address = "g1py6s9sstu2vdas3el9m8njvppnkcfp5vx9vpgr"

var (
	lastAnchor = avl.NewTree() // caller -> height of their last anchor, decimal
	records    []receipt.Receipt
	acc        receipt.Accumulator
	feesPaid   int64 // every one of them sent to the treasury
)

// Anchor records root (64 lowercase hexadecimal characters) and returns the receipt's id. The fee is sent with the
// call and goes to the treasury before the call ends.
func Anchor(cur realm, root string) uint64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("anchor with a direct call: coins sent with a run or by another realm do not arrive here")
	}
	caller := prev.Address()
	digest, err := receipt.ParseDigest(root)
	if err != nil {
		panic("the root: " + err.Error())
	}
	height := runtime.ChainHeight()
	if last, ok := lastAnchor.Get(caller.String()).(string); ok {
		at, _ := strconv.ParseInt(last, 10, 64)
		if height-at < MinBlocksBetween {
			panic("one anchor per " + strconv.FormatInt(MinBlocksBetween, 10) + " blocks for each caller; the next at height " +
				strconv.FormatInt(at+MinBlocksBetween, 10))
		}
	}
	if sent := sentUgnot(); sent != Fee {
		panic("send exactly " + strconv.FormatInt(Fee, 10) + denom + " with the call, and nothing else; " +
			strconv.FormatInt(sent, 10) + denom + " came")
	}

	r := receipt.Receipt{
		ChainID: runtime.ChainID(),
		Realm:   cur.PkgPath(),
		Kind:    receipt.KindAnchor,
		ID:      uint64(len(records)) + 1,
		Height:  height,
		Caller:  caller.String(),
		Amount:  Fee,
		Digest:  digest,
	}
	records = append(records, r)
	acc.Append(r.LeafHash())
	lastAnchor.Set(caller.String(), strconv.FormatInt(height, 10))
	feesPaid += Fee
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), Treasury, chain.Coins{chain.NewCoin(denom, Fee)})
	chain.Emit("ArobiAnchor",
		"id", strconv.FormatUint(r.ID, 10),
		"root", root,
		"height", strconv.FormatInt(height, 10),
		"fee_to", Treasury.String(),
		"leaf", receipt.Hex(r.LeafHash()),
		"size", strconv.FormatUint(acc.Size(), 10),
		"tree", receipt.Hex(acc.Root()),
	)
	return r.ID
}

// Sweep sends to the treasury any ugnot that reached this realm outside an anchor. Anyone may call it; the coins can
// only go to the treasury.
func Sweep(cur realm) int64 {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	amount := bk.GetCoin(cur.Address(), denom)
	if amount > 0 {
		bk.SendCoins(cur.Address(), Treasury, chain.Coins{chain.NewCoin(denom, amount)})
		chain.Emit("ArobiSwept", "to", Treasury.String(), "amount", strconv.FormatInt(amount, 10))
	}
	return amount
}

// Size is the number of anchors.
func Size() uint64 {
	return acc.Size()
}

// Root is the accumulator's root over every anchor, as 64 hexadecimal characters.
func Root() string {
	return receipt.Hex(acc.Root())
}

// ProofFor is the audit path of anchor id in the tree of the first size anchors, hashes in hexadecimal separated by
// commas.
func ProofFor(id, size uint64) string {
	if id == 0 || id > uint64(len(records)) {
		panic("no anchor " + strconv.FormatUint(id, 10))
	}
	proof, err := acc.Proof(id-1, size)
	if err != nil {
		panic(err.Error())
	}
	out := ""
	for i, h := range proof {
		if i > 0 {
			out += ","
		}
		out += receipt.Hex(h)
	}
	return out
}

// Render shows the count, the root, where fees go and the last anchors.
func Render(path string) string {
	out := "# Anchors\n\nAnchors: " + strconv.FormatUint(acc.Size(), 10) + "\n\nRoot: " + receipt.Hex(acc.Root()) +
		"\n\nEach anchor's fee goes to Arobi's treasury wallet " + Treasury.String() + ".\n\n"
	start := 0
	if len(records) > 20 {
		start = len(records) - 20
	}
	for i := len(records) - 1; i >= start; i-- {
		r := records[i]
		out += "- " + strconv.FormatUint(r.ID, 10) + ": " + receipt.Hex(r.Digest) + " at height " + strconv.FormatInt(r.Height, 10) + "\n"
	}
	return out
}

func sentUgnot() int64 {
	var n int64
	for _, c := range unsafe.OriginSend() {
		if c.Amount == 0 {
			continue
		}
		if c.Denom != denom || c.Amount < 0 {
			panic("only " + denom + " is taken")
		}
		n += c.Amount
	}
	return n
}
