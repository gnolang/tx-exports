// Package bchrelay keeps the best Bitcoin Cash header chain on Gno.land.
//
// It is btcrelay for Bitcoin Cash, with the same calls. Anyone may submit
// headers. A batch is accepted only if every header links to the previous
// one, carries the difficulty Bitcoin Cash requires at its height (ASERT, in
// bchspv), meets it, and has a valid timestamp, and only if the resulting
// chain has more accumulated work than the current one. A heavier branch
// replaces the current blocks from its fork point.
//
// Two things to know before paying with it. Bitcoin Cash has far less mining
// power than Bitcoin and the same machines mine both, so a block here is
// cheaper to fake: ask for more confirmations than on Bitcoin. And nodes such
// as Bitcoin Cash Node refuse a reorg deeper than 10 blocks, whatever its
// work; this relay follows work alone.
//
// The chain starts from a checkpoint hard-coded in checkpoint.gno, so anyone
// can read the source and check which block it trusts. Only the most recent
// keepWindow blocks are stored; older ones are deleted, which refunds their
// storage deposit.
//
// Storage layout: one AVL tree keyed by height, one struct of primitive
// fields per block, as in btcrelay.
package bchrelay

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
	bchspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bchspv"
	btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"
)

// The checkpoint and the stored window (keepWindow, pruneSlack) are in checkpoint.gno.
const (
	maxBatch       = 200         // headers per SubmitHeaders call
	maxFutureDrift = 2 * 60 * 60 // seconds a header may run ahead of Gno block time
	medianSpan     = 11          // blocks in the median-time-past rule
)

var (
	ErrBadHex       = errors.New("bchrelay: headers must be hex of 80-byte headers")
	ErrBatchSize    = errors.New("bchrelay: too many headers in one call")
	ErrUnknownPrev  = errors.New("bchrelay: first header does not link to the block at parentHeight")
	ErrBrokenLink   = errors.New("bchrelay: headers are not consecutive")
	ErrTimeTooOld   = errors.New("bchrelay: header time is not after the median of the last 11 blocks")
	ErrTimeFuture   = errors.New("bchrelay: header time is too far in the future")
	ErrNotHeavier   = errors.New("bchrelay: branch does not add work to the best chain")
	ErrPrunedParent = errors.New("bchrelay: parent is older than the stored window")
)

// entry is one stored block. Work is the work accumulated since the
// checkpoint as four 64-bit limbs, W0 least significant.
type entry struct {
	Hash           string // 32 raw bytes, internal order
	Raw            string // the 80-byte header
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

const network = "bitcoin-cash"

var (
	blocks     = avl.NewTree() // heightKey(h) -> *entry, best chain only
	tip        *entry          // same object as the tree's entry at tipHeight, kept here to skip a tree read
	recent     []uint32        // timestamps of the last (up to) 11 blocks ending at tip, oldest first
	tipHeight  uint64
	lowest     uint64 // lowest height still stored
	checkpoint string // hash of the checkpoint block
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
	if err := bchspv.CheckHeader(h, checkpointHeight, checkpointPrevTimes[len(checkpointPrevTimes)-1]); err != nil {
		panic(err)
	}
	w := workFor(h.Bits)
	e := &entry{Hash: string(h.Hash[:]), Raw: string(raw), W0: w[0], W1: w[1], W2: w[2], W3: w[3]}
	blocks.Set(heightKey(checkpointHeight), e)
	if len(checkpointPrevTimes) != medianSpan-1 {
		panic("checkpoint.gno must list the 10 timestamps before the checkpoint")
	}
	tip = e
	recent = append(append(make([]uint32, 0, medianSpan), checkpointPrevTimes...), h.Time)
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
		// After pruning, a parent within 10 blocks of the bottom of the window
		// would leave the median-time-past rule fewer than 11 timestamps.
		if lowest != checkpointHeight && parentHeight < lowest+medianSpan-1 {
			panic(ErrPrunedParent)
		}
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
	if err := bchspv.CheckHeader(h, height, parent.time()); err != nil {
		return nil, err
	}
	if int64(h.Time) > now+maxFutureDrift {
		return nil, ErrTimeFuture
	}
	if h.Time <= median(times) {
		return nil, ErrTimeTooOld
	}
	w := workFor(h.Bits)
	e := &entry{Hash: string(h.Hash[:]), Raw: raw}
	var c uint64
	e.W0, c = bits.Add64(parent.W0, w[0], 0)
	e.W1, c = bits.Add64(parent.W1, w[1], c)
	e.W2, c = bits.Add64(parent.W2, w[2], c)
	e.W3, _ = bits.Add64(parent.W3, w[3], c)
	return e, nil
}

// recentTimes returns the timestamps of the 11 blocks ending at height,
// oldest first. Just after the checkpoint, the missing older ones come from
// checkpointPrevTimes.
func recentTimes(height uint64) []uint32 {
	times := make([]uint32, 0, medianSpan+1)
	from := lowest
	if height >= lowest+medianSpan-1 {
		from = height - (medianSpan - 1)
	}
	if missing := int(medianSpan) - int(height-from+1); missing > 0 && lowest == checkpointHeight {
		times = append(times, checkpointPrevTimes[len(checkpointPrevTimes)-missing:]...)
	}
	for h := from; h <= height; h++ {
		times = append(times, get(h).time())
	}
	return times
}

// median of the 11 timestamps (Bitcoin Cash's median-time-past).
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
	w, err := btcspv.WorkForBits(compact)
	if err != nil {
		panic(err)
	}
	var limbs [4]uint64
	for i := 0; i < 4; i++ {
		limbs[i] = new(u256.Uint).Rsh(w, uint(64*i)).Uint64()
	}
	return limbs
}

// Network names the chain this relay follows.
func Network() string {
	return network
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

// VerifyRawTx parses a raw transaction (rejecting 64-byte ones) and checks
// it with VerifyTx. It returns the txid in display order, or "" if the
// transaction is not proven.
func VerifyRawTx(rawTxHex string, height uint64, proofHex string, index uint32, minConf uint64) string {
	raw, err := hex.DecodeString(rawTxHex)
	if err != nil {
		return ""
	}
	tx, err := btcspv.ParseTx(raw)
	if err != nil {
		return ""
	}
	txid := tx.TxID.Hex()
	if !VerifyTx(txid, height, proofHex, index, minConf) {
		return ""
	}
	return txid
}

// TipTime returns the timestamp in the best block's header (Unix seconds).
func TipTime() uint32 {
	return tip.time()
}

// Status describes the relay as JSON, for web clients.
func Status() string {
	return ufmt.Sprintf(`{"network":"%s","tip":%d,"hash":"%s","time":%d,"lowest":%d,"checkpoint":%d}`,
		network, tipHeight, hashHex(tip.Hash), uint64(tip.time()), lowest, uint64(checkpointHeight))
}

// Tip returns the height and hash of the best known Bitcoin Cash block.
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
// at least minConf confirmations on the best chain (see Confirmations).
// proofHex is the Merkle siblings, leaf to root, each 32 bytes in display
// order, concatenated.
//
// The txid must come from parsing a real transaction (btcspv.ParseTx, which
// rejects 64-byte transactions): an inner Merkle node with a shorter proof
// also verifies. Callers holding only a raw transaction should use VerifyRawTx.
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
