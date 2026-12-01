// Package btcrelay keeps the best Bitcoin header chain on Gno.land.
//
// Anyone may submit headers. A batch is accepted only if every header links
// to the previous one, carries the difficulty Bitcoin requires at its
// height, meets it, and has a valid timestamp, and only if the resulting
// chain has more accumulated work than the current one. A heavier branch
// replaces the current blocks from its fork point, as a Bitcoin reorg does.
//
// The chain starts from a checkpoint hard-coded below, so anyone can read
// the source and check which block it trusts. Only the most recent
// keepWindow blocks are stored; older ones are deleted, which refunds their
// storage deposit.
//
// Storage layout: one AVL tree keyed by height, one struct of primitive
// fields per block. Arrays and pointed-to structs are avoided because each
// is persisted as a separate object.
package btcrelay

import (
	"chain"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"math/bits"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	u256 "gno.land/p/onbloc/uint256/v0"
	"gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv"
)

// Checkpoint: Bitcoin mainnet block 977760 (0000000000000000000141189eb49e8b217f8e8dc9871358c4661d9f13f345cc),
// the first block of a difficulty period (977760 % 2016 == 0).
const (
	checkpointHeight = 977760
	checkpointHeader = "0040bf31bfddb3ed4ce890a6cd46f25dfc6c8b324096898e894c01000000000000000000a65c6dc9d964e093e833374e7905849eef42f34000bc039f960f9e2d8c4d5edc6012096ba3f00117c42a2697"

	maxBatch       = 200         // headers per SubmitHeaders call (also the deepest reorg handled)
	keepWindow     = 288         // blocks kept; older ones are pruned (about two days)
	pruneSlack     = 32          // prune only once this many extra blocks pile up, so deletes are batched
	maxFutureDrift = 2 * 60 * 60 // seconds a header may run ahead of Gno block time
	medianSpan     = 11          // blocks in Bitcoin's median-time-past rule
)

var (
	ErrBadHex       = errors.New("btcrelay: headers must be hex of 80-byte headers")
	ErrBatchSize    = errors.New("btcrelay: too many headers in one call")
	ErrUnknownPrev  = errors.New("btcrelay: first header does not link to the block at parentHeight")
	ErrBrokenLink   = errors.New("btcrelay: headers are not consecutive")
	ErrWrongBits    = errors.New("btcrelay: header carries the wrong difficulty for its height")
	ErrTimeTooOld   = errors.New("btcrelay: header time is not after the median of the last 11 blocks")
	ErrTimeFuture   = errors.New("btcrelay: header time is too far in the future")
	ErrNotHeavier   = errors.New("btcrelay: branch does not add work to the best chain")
	ErrPrunedParent = errors.New("btcrelay: parent is older than the stored window")
)

// entry is one stored block. Work is the work accumulated since the
// checkpoint as four 64-bit limbs, W0 least significant.
type entry struct {
	Hash           string // 32 raw bytes, internal order
	Raw            string // the 80-byte header
	PeriodStart    uint32 // timestamp of the first block of this block's difficulty period
	W0, W1, W2, W3 uint64
}

func (e *entry) prev() string       { return e.Raw[4:36] }
func (e *entry) merkleRoot() string { return e.Raw[36:68] }
func (e *entry) time() uint32       { return binary.LittleEndian.Uint32([]byte(e.Raw[68:72])) }
func (e *entry) bits() uint32       { return binary.LittleEndian.Uint32([]byte(e.Raw[72:76])) }

func (e *entry) heavierThan(o *entry) bool {
	if e.W3 != o.W3 {
		return e.W3 > o.W3
	}
	if e.W2 != o.W2 {
		return e.W2 > o.W2
	}
	if e.W1 != o.W1 {
		return e.W1 > o.W1
	}
	return e.W0 > o.W0
}

var (
	params     = btcspv.Mainnet()
	blocks     = avl.NewTree() // heightKey(h) -> *entry, best chain only
	tip        *entry          // same object as the tree's entry at tipHeight, kept here to skip a tree read
	recent     []uint32        // timestamps of the last (up to) 11 blocks ending at tip, oldest first
	tipHeight  uint64
	lowest     uint64 // lowest height still stored
	checkpoint string // hash of the checkpoint block

	workCacheBits uint32
	workCache     [4]uint64
)

func init() {
	raw, err := hex.DecodeString(checkpointHeader)
	if err != nil {
		panic(err)
	}
	h, err := btcspv.ParseHeader(raw)
	if err != nil {
		panic(err)
	}
	if err := btcspv.CheckProofOfWork(h, params); err != nil {
		panic(err)
	}
	if checkpointHeight%params.Interval != 0 {
		panic("checkpoint must start a difficulty period")
	}
	w := workFor(h.Bits)
	e := &entry{Hash: string(h.Hash[:]), Raw: string(raw), PeriodStart: h.Time, W0: w[0], W1: w[1], W2: w[2], W3: w[3]}
	blocks.Set(heightKey(checkpointHeight), e)
	tip, recent = e, []uint32{h.Time}
	tipHeight, lowest, checkpoint = checkpointHeight, checkpointHeight, e.Hash
}

// SubmitHeaders extends or reorganizes the best chain. parentHeight is the
// height of the stored block the first header builds on; headersHex is one
// or more 80-byte headers, hex encoded and concatenated, each building on
// the previous one. Headers that repeat stored blocks are skipped. It
// returns how many blocks were written.
func SubmitHeaders(_ realm, parentHeight uint64, headersHex string) int {
	raw, err := hex.DecodeString(headersHex)
	if err != nil || len(raw) == 0 || len(raw)%btcspv.HeaderSize != 0 {
		panic(ErrBadHex)
	}
	n := len(raw) / btcspv.HeaderSize
	if n > maxBatch {
		panic(ErrBatchSize)
	}
	if parentHeight < lowest || parentHeight > tipHeight {
		panic(ErrPrunedParent)
	}
	// The common case extends the tip: use the cached tip and timestamps
	// instead of reading the tree (each first tree read costs millions of gas).
	extendsTip := parentHeight == tipHeight
	parent := tip
	if !extendsTip {
		parent = get(parentHeight)
	}

	// Skip a prefix that matches blocks already stored.
	i := 0
	for ; i < n && parentHeight+1 <= tipHeight; i++ {
		h, _ := btcspv.ParseHeader(raw[i*btcspv.HeaderSize : (i+1)*btcspv.HeaderSize])
		stored := get(parentHeight + 1)
		if string(h.Hash[:]) != stored.Hash {
			break
		}
		parentHeight++
		parent = stored
	}
	if i == n {
		return 0
	}

	var times []uint32
	if extendsTip {
		times = append(make([]uint32, 0, medianSpan+1), recent...)
	} else {
		times = recentTimes(parentHeight)
	}
	now := time.Now().Unix()
	branch := make([]*entry, 0, n-i)
	for ; i < n; i++ {
		chunk := raw[i*btcspv.HeaderSize : (i+1)*btcspv.HeaderSize]
		h, err := btcspv.ParseHeader(chunk)
		if err != nil {
			panic(err)
		}
		e, err := accept(h, string(chunk), parent, parentHeight+uint64(len(branch))+1, times, now)
		if err == ErrBrokenLink && len(branch) == 0 {
			err = ErrUnknownPrev
		}
		if err != nil {
			panic(ufmt.Sprintf("header %d (%s): %s", i, h.Hash.Hex(), err.Error()))
		}
		times = append(times, h.Time)
		if len(times) > medianSpan {
			times = times[1:]
		}
		branch = append(branch, e)
		parent = e
	}
	newTip := branch[len(branch)-1]
	if !newTip.heavierThan(tip) {
		panic(ErrNotHeavier)
	}

	// Write the branch, dropping any old blocks above the new tip.
	start := parentHeight + 1
	for j, e := range branch {
		blocks.Set(heightKey(start+uint64(j)), e)
	}
	newTipHeight := start + uint64(len(branch)) - 1
	for h := newTipHeight + 1; h <= tipHeight; h++ {
		blocks.Remove(heightKey(h))
	}
	tipHeight, tip = newTipHeight, newTip
	recent = append(make([]uint32, 0, len(times)), times...)
	prune()
	chain.Emit("NewTip", "height", strconv.FormatUint(tipHeight, 10), "hash", hashHex(newTip.Hash))
	return len(branch)
}

// accept checks one header against its parent and returns the entry to store.
func accept(h btcspv.Header, raw string, parent *entry, height uint64, times []uint32, now int64) (*entry, error) {
	if string(h.PrevHash[:]) != parent.Hash {
		return nil, ErrBrokenLink
	}
	want := parent.bits()
	periodStart := parent.PeriodStart
	if height%params.Interval == 0 {
		next, err := btcspv.NextBits(parent.bits(), parent.PeriodStart, parent.time(), params)
		if err != nil {
			return nil, err
		}
		want = next
		periodStart = h.Time
	}
	if h.Bits != want {
		return nil, ErrWrongBits
	}
	if err := btcspv.CheckProofOfWork(h, params); err != nil {
		return nil, err
	}
	if int64(h.Time) > now+maxFutureDrift {
		return nil, ErrTimeFuture
	}
	if h.Time <= median(times) {
		return nil, ErrTimeTooOld
	}
	w := workFor(h.Bits)
	e := &entry{Hash: string(h.Hash[:]), Raw: raw, PeriodStart: periodStart}
	var c uint64
	e.W0, c = bits.Add64(parent.W0, w[0], 0)
	e.W1, c = bits.Add64(parent.W1, w[1], c)
	e.W2, c = bits.Add64(parent.W2, w[2], c)
	e.W3, _ = bits.Add64(parent.W3, w[3], c)
	return e, nil
}

// recentTimes returns the timestamps of up to 11 stored blocks ending at height.
func recentTimes(height uint64) []uint32 {
	times := make([]uint32, 0, medianSpan+1)
	from := lowest
	if height >= lowest+medianSpan-1 {
		from = height - (medianSpan - 1)
	}
	for h := from; h <= height; h++ {
		times = append(times, get(h).time())
	}
	return times
}

// median of up to 11 timestamps (Bitcoin's median-time-past). Near the
// checkpoint fewer blocks are known; the median of those is used.
func median(times []uint32) uint32 {
	s := make([]uint32, len(times))
	copy(s, times)
	for i := 1; i < len(s); i++ {
		for j := i; j > 0 && s[j] < s[j-1]; j-- {
			s[j], s[j-1] = s[j-1], s[j]
		}
	}
	return s[len(s)/2]
}

// prune deletes blocks that fell out of the window, refunding their deposit.
// It waits until pruneSlack extra blocks pile up, so that consecutive deletes
// share one rewrite of the tree's upper nodes.
func prune() {
	if tipHeight-lowest < keepWindow+pruneSlack {
		return
	}
	for tipHeight-lowest >= keepWindow {
		blocks.Remove(heightKey(lowest))
		lowest++
	}
}

// workFor returns the work for a compact target as four 64-bit limbs.
func workFor(compact uint32) [4]uint64 {
	if workCacheBits == compact && workCache != [4]uint64{} {
		return workCache
	}
	w, err := btcspv.WorkForBits(compact)
	if err != nil {
		panic(err)
	}
	var limbs [4]uint64
	for i := 0; i < 4; i++ {
		limbs[i] = new(u256.Uint).Rsh(w, uint(64*i)).Uint64()
	}
	workCacheBits, workCache = compact, limbs
	return limbs
}

func get(height uint64) *entry {
	return blocks.Get(heightKey(height)).(*entry)
}

// heightKey is the 8-byte big-endian height: it sorts like the number and is
// far cheaper to build than a formatted decimal string.
func heightKey(h uint64) string {
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], h)
	return string(b[:])
}

func keyHeight(k string) uint64 {
	return binary.BigEndian.Uint64([]byte(k))
}

func hashHex(key string) string {
	var h btcspv.Hash
	copy(h[:], key)
	return h.Hex()
}

// Tip returns the height and hash of the best known Bitcoin block.
func Tip() (uint64, string) {
	return tipHeight, hashHex(tip.Hash)
}

// Window returns the lowest and highest heights currently stored.
func Window() (uint64, uint64) {
	return lowest, tipHeight
}

// Confirmations returns how many blocks confirm the block with this hash at
// this height on the best chain (1 for the tip), or 0 if that block is not
// on the best chain or has been pruned.
func Confirmations(height uint64, blockHashHex string) uint64 {
	if height < lowest || height > tipHeight {
		return 0
	}
	h, err := btcspv.HashFromHex(blockHashHex)
	if err != nil || get(height).Hash != string(h[:]) {
		return 0
	}
	return tipHeight - height + 1
}

// VerifyTx reports whether txid is included in the block at height with
// at least minConf confirmations on the best chain. proofHex is the Merkle
// siblings, leaf to root, each 32 bytes in display order, concatenated
// (mempool.space's merkle-proof endpoint, joined).
func VerifyTx(txidHex string, height uint64, proofHex string, index uint32, minConf uint64) bool {
	if minConf == 0 || height < lowest || height > tipHeight || tipHeight-height+1 < minConf {
		return false
	}
	txid, err := btcspv.HashFromHex(txidHex)
	if err != nil || len(proofHex)%64 != 0 {
		return false
	}
	var sibs []btcspv.Hash
	for i := 0; i < len(proofHex); i += 64 {
		s, err := btcspv.HashFromHex(proofHex[i : i+64])
		if err != nil {
			return false
		}
		sibs = append(sibs, s)
	}
	var root btcspv.Hash
	copy(root[:], get(height).merkleRoot())
	return btcspv.VerifyMerkle(txid, root, sibs, index)
}
