package speakeasy

import (
	"encoding/hex"
	"strconv"
)

// Storage layout notes. On gno.land a transaction pays per stored object it
// touches (~59k gas to read, ~24k to write) and per byte it adds (100 ugnot
// of storage deposit, refundable). An avl insert touches O(log n) node
// objects, loads the avl code, and stores ~1 KiB of node overhead per entry,
// so the hot paths below avoid it and pack 32-byte entries into strings.

// shard is one stored object holding packed 32-byte entries.
type shard struct {
	data string
}

// nullifierShards spreads spent nullifier hashes over 256 objects by their
// last byte. Entries are stored hex-encoded (64 chars) and sorted, so a
// lookup is a binary search and SpentShard returns the stored string as-is:
// any per-byte loop in the VM costs thousands of gas per byte, which an
// attacker grinding nullifiers into one shard could use to make the query
// unanswerable. Hex of big-endian bytes sorts like the bytes, so order is
// preserved. What remains linear is reading and rewriting the shard's bytes
// (~37 gas/byte): ~9M gas for a shard an attacker has forced to 8k entries,
// at a cost of thousands of deposit/withdraw cycles. Allocated in init so
// the deployer, not the first withdrawer, pays the array's storage.
var nullifierShards [256]*shard

func initTables() {
	for i := range nullifierShards {
		nullifierShards[i] = &shard{}
	}
}

// nullifierShard picks the shard for a 32-byte nullifier hash.
func nullifierShard(nh []byte) *shard { return nullifierShards[nh[31]] }

// search returns the slot where the 64-char entry nh is or would be
// inserted, and whether it is present.
func search(data, nh string) (int, bool) {
	lo, hi := 0, len(data)/64
	for lo < hi {
		mid := (lo + hi) / 2
		e := data[mid*64 : mid*64+64]
		if e == nh {
			return mid, true
		}
		if e < nh {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, false
}

func isSpent(nh []byte) bool {
	_, found := search(nullifierShard(nh).data, hex.EncodeToString(nh))
	return found
}

func markSpent(nh []byte) {
	s := nullifierShard(nh)
	h := hex.EncodeToString(nh)
	i, found := search(s.data, h)
	if found {
		panic("note already spent")
	}
	s.data = s.data[:i*64] + h + s.data[i*64:]
}

// SpentShard returns shard i (the nullifier hash's last byte) as
// concatenated hex, 64 chars per entry, sorted. Wallets check their own
// notes against a whole shard locally, so the RPC node learns only one byte
// of the nullifier instead of all of it.
func SpentShard(i int) string {
	if i < 0 || i >= len(nullifierShards) {
		return ""
	}
	return nullifierShards[i].data
}

// Commitments are append-only: deposits only ever write the newest chunk.
// The open chunk lives in one object; every chunkSize deposits it moves
// into an avl tree for random access by Commitments (a free query), so
// the avl cost is paid once per chunkSize deposits.
const chunkSize = 256

var (
	openChunk  = &shard{}
	fullChunks = newChunkIndex()
)

func appendCommitment(idx uint64, cm []byte) {
	openChunk.data += string(cm)
	if len(openChunk.data) == chunkSize*32 {
		fullChunks.Set(chunkKey(idx/chunkSize), openChunk.data)
		openChunk.data = ""
	}
}

// chunkData returns the packed leaves of chunk c.
func chunkData(c uint64) string {
	if c == nextIndex/chunkSize {
		return openChunk.data
	}
	s, _ := fullChunks.Get(chunkKey(c)).(string)
	return s
}

// chunkKey zero-pads so avl iteration follows leaf order.
func chunkKey(c uint64) string {
	s := strconv.FormatUint(c, 10)
	for len(s) < 5 { // 2^20 / 256 chunks fit in 5 digits
		s = "0" + s
	}
	return s
}
