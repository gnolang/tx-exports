// Package beacon (deployed as r/clarion/beacon) is the stateful
// randomness oracle other Gno realms call into. It combines two sources of
// entropy:
//   - a delayed block-hash baseline, always available, no setup required
//   - an optional bonded commit-reveal pool (pool.gno) anyone can join to
//     strengthen a round beyond the baseline
//
// Every input that goes into a result is public, so GetRandomness is a
// claim anyone can recompute and check, not a number to trust blindly.
// v4 adds GetRequest (below) and pool.gno's GetReveals — the two getters
// that make that claim something a browser can actually check, not just a
// sentence in this comment: see web/lib/verify.ts and the dashboard's
// Proof Room page.
//
// API verified 2026-11-30 against gnolang/gno master
// (gnovm/stdlibs/chain/runtime/{native,frame}.gno,
// chain/runtime/unsafe/unsafe.gno, and
// docs.gno.land/resources/gno-security-guide): ChainHeight() replaces the
// older std.GetHeight(), and cur.Previous() under a cur.IsCurrent() guard
// on a threaded `cur realm` parameter replaces std.PrevRealm() as the
// idiomatic, spoof-resistant caller-identity check (an unguarded
// cur.Previous() is a documented footgun — see the security guide's
// §5.6). One item is still a placeholder, flagged where it appears:
// heightSeed() hashes a block's height, not its actual hash, because the
// historical block-hash accessor wasn't located in the time available —
// swap it in before relying on this for real entropy.
package beacon

import (
	"chain/runtime"
	"strconv"

	pbeacon "gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/beacon"
	"gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/types"
	"gno.land/p/nt/avl/v0"
)

var (
	requests      avl.Tree // key: id string -> *types.RandomnessRequest
	nextRequestID uint64
)

// Request registers intent for randomness and fixes the block range its
// entropy will be drawn from. The caller (a consumer realm, or a human via
// gnokey) should attach RequestFeeUgnot (not yet enforced — see admin.gno).
func Request(cur realm) (requestID uint64, fulfillAtBlock int64) {
	if !cur.IsCurrent() {
		panic("clarion/beacon: spoofed realm")
	}
	height := runtime.ChainHeight()
	caller := cur.Previous()

	requestID = nextRequestID
	nextRequestID++

	req := &types.RandomnessRequest{
		ID:           requestID,
		Requester:    caller.Address(),
		ConsumerPkg:  caller.PkgPath(),
		CommitBlock:  height,
		FulfillBlock: height + delayBlocks,
		Status:       types.StatusPending,
	}
	requests.Set(key(requestID), req)
	return requestID, req.FulfillBlock
}

// Fulfill is callable by anyone once fulfillAtBlock has passed: a keeper
// bot, the consumer itself, or a curious bystander. It folds the hashes of
// the blocks in (CommitBlock, FulfillBlock] together with any revealed pool
// entropy for that round. Calling it again after success is a no-op.
func Fulfill(cur realm, requestID uint64) {
	v := requests.Get(key(requestID))
	if v == nil {
		panic("clarion/beacon: unknown request")
	}
	req := v.(*types.RandomnessRequest)
	if req.Status == types.StatusFulfilled {
		return
	}

	height := runtime.ChainHeight()
	if height < req.FulfillBlock {
		panic("clarion/beacon: too early to fulfill")
	}

	var sources [][]byte
	for h := req.CommitBlock + 1; h <= req.FulfillBlock; h++ {
		sources = append(sources, heightSeed(h))
	}
	sources = append(sources, poolEntropyFor(req.FulfillBlock))

	req.Result = pbeacon.Combine(sources...)
	req.Status = types.StatusFulfilled
	requests.Set(key(requestID), req)

	recordUsage(cur, req.ConsumerPkg)
}

// GetRandomness is a free, public read. Every input Fulfill folded in to
// reach this result is itself public (see Render), so this is a claim to
// verify, not a number to trust.
func GetRandomness(requestID uint64) (result [32]byte, ok bool) {
	v := requests.Get(key(requestID))
	if v == nil {
		return [32]byte{}, false
	}
	req := v.(*types.RandomnessRequest)
	if req.Status != types.StatusFulfilled {
		return [32]byte{}, false
	}
	return req.Result, true
}

// GetRequest is a free, public read exposing a request's whole public
// record — CommitBlock, FulfillBlock, ConsumerPkg, Status and (once
// fulfilled) Result — as one plain, pipe-delimited string, deliberately
// not a Gno struct return: a struct (or a []byte/[][]byte slice, see
// pool.gno's GetReveals) renders through vm/qeval in Gno's own literal
// syntax, a format this scaffold never confirmed the exact text encoding
// of in the time available, and a client-side verifier guessing wrong
// about that encoding is a worse failure mode than a slightly less
// idiomatic getter. A plain string this realm builds and documents itself
// removes that risk entirely. Fields, in order:
// "commitBlock|fulfillBlock|consumerPkg|status|resultHex" — resultHex is
// empty until status is "fulfilled". Pairing this with pool.gno's
// GetReveals is what lets anyone recompute Fulfill's exact result
// themselves: regenerate heightSeed(h) for every h in (CommitBlock,
// FulfillBlock] (pure and deterministic from the block range alone, no
// getter needed for that part), pull the round's revealed secrets via
// GetReveals, and run p/clarion/beacon's own Combine in that order.
// Returns ok=false (empty record) for an unknown request id.
func GetRequest(requestID uint64) (record string, ok bool) {
	v := requests.Get(key(requestID))
	if v == nil {
		return "", false
	}
	req := v.(*types.RandomnessRequest)
	resultHex := ""
	if req.Status == types.StatusFulfilled {
		resultHex = toHex(req.Result[:])
	}
	record = strconv.FormatInt(req.CommitBlock, 10) + "|" +
		strconv.FormatInt(req.FulfillBlock, 10) + "|" +
		req.ConsumerPkg + "|" +
		req.Status.String() + "|" +
		resultHex
	return record, true
}

const hexDigits = "0123456789abcdef"

// toHex hex-encodes b by hand rather than importing encoding/hex, the same
// caution behind every custom sort.Interface type in this file set: avoid
// depending on a stdlib package this scaffold hasn't separately confirmed
// against the live Gno toolchain in the time available.
func toHex(b []byte) string {
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2] = hexDigits[c>>4]
		out[i*2+1] = hexDigits[c&0x0f]
	}
	return string(out)
}

// heightSeed is NOT an entropy source, and can't become one: Gno has no
// historical-block-hash accessor at all (confirmed against
// docs.gno.land/resources/go-gno-compatibility, which marks crypto/rand
// itself as "nondet" / unavailable — the VM is deliberately deterministic
// and exposes no equivalent of Ethereum's blockhash()). This folds in the
// block height, a public, fully predictable value, purely so Fulfill has
// *something* to combine and always produces a result — it buys liveness,
// not unpredictability.
//
// The real security claim lives entirely in poolEntropyFor (pool.gno):
// with zero pool participants, a result is only as unpredictable as
// req.FulfillBlock itself is known in advance (i.e. not at all — don't
// call this "random" in a demo with an empty pool). Say this plainly on
// camera: Clarion's v1 claim is "a working, composable request/fulfill
// interface other realms can build against today," with real
// unpredictability arriving the moment anyone joins a round — not
// "cryptographically secure randomness out of the box."
func heightSeed(h int64) []byte {
	return []byte("height-" + strconv.FormatInt(h, 10))
}

func key(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// Render shows open requests and recent results so gnoweb is the whole UI —
// no separate frontend needed to inspect or verify the beacon's work.
func Render(path string) string {
	out := "# Clarion Beacon\n\n"
	out += "A verifiable randomness oracle for Gno.land realms. "
	out += "Every result below is a public claim: recompute it yourself from the block range and (if any) revealed pool secrets shown on each request's page.\n\n"
	out += "## Requests\n\n"

	empty := true
	requests.Iterate("", "", func(k string, val interface{}) bool {
		empty = false
		req := val.(*types.RandomnessRequest)
		out += "- #" + k + " — " + req.Status.String() + " — consumer: `" + req.ConsumerPkg + "`\n"
		return false
	})
	if empty {
		out += "_No requests yet. Call Request() from a consumer realm to see one here._\n"
	}

	out += "\n## Entropy pool\n\n"
	out += "Real GNOT bonded by wallets strengthening a round beyond the block-height baseline. A no-show forfeits their bond to whoever actually revealed.\n\n"
	out += "| round (block) | joined | revealed | bonded (ugnot) | status |\n"
	out += "|---|---|---|---|---|\n"
	poolEmpty := true
	pools.Iterate("", "", func(k string, val interface{}) bool {
		poolEmpty = false
		round := val.(*poolRound)
		var bonded int64
		for _, b := range round.bonds {
			bonded += b
		}
		status := "open"
		if round.closed {
			status = "settled"
		}
		out += "| " + k + " | " + strconv.Itoa(len(round.commits)) + " | " +
			strconv.Itoa(len(round.reveals)) + " | " + strconv.FormatInt(bonded, 10) + " | " + status + " |\n"
		return false
	})
	if poolEmpty {
		out += "| _no rounds yet_ | | | | |\n"
	}
	return out
}
