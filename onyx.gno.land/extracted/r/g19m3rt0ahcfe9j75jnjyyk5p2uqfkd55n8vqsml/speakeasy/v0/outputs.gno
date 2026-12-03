package speakeasy

import (
	"encoding/hex"
	"strconv"
)

// The outputs log: every Transact output's commitment and encrypted note,
// in submission order, 104 bytes per entry. Wallets page through it and
// trial-decrypt to find notes sent to them, so no event indexer is needed.
// Like the commitments, it appends to one open chunk and moves a full chunk
// into an avl tree every outChunk entries.
const (
	outEntry = 32 + cipherSize
	outChunk = 64
)

var (
	outOpen   = &shard{}
	outFull   = newChunkIndex()
	outCount  uint64
)

func appendOutput(cm, enc []byte) {
	outOpen.data += string(cm) + string(enc)
	outCount++
	if outCount%outChunk == 0 {
		outFull.Set(outKey(outCount/outChunk-1), outOpen.data)
		outOpen.data = ""
	}
}

func outKey(c uint64) string {
	s := strconv.FormatUint(c, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func outData(c uint64) string {
	if c == outCount/outChunk {
		return outOpen.data
	}
	s, _ := outFull.Get(outKey(c)).(string)
	return s
}

// OutputCount returns how many outputs have been logged.
func OutputCount() uint64 { return outCount }

// Outputs returns up to count log entries from start as comma-separated
// hex, each 208 hex chars: commitment (64) then encrypted note (144).
func Outputs(start, count int) string {
	if start < 0 || count <= 0 || uint64(start) >= outCount {
		return ""
	}
	if count > maxPage {
		count = maxPage
	}
	out := make([]byte, 0, count*(outEntry*2+1))
	for i := start; i < start+count && uint64(i) < outCount; i++ {
		c := outData(uint64(i) / outChunk)
		off := (i % outChunk) * outEntry
		if i > start {
			out = append(out, ',')
		}
		n := len(out)
		out = append(out, make([]byte, outEntry*2)...)
		hex.Encode(out[n:], []byte(c[off:off+outEntry]))
	}
	return string(out)
}

// The nullifier log: every spent nullifier in spend order, 32 bytes each.
// Wallets download all of it (incrementally) and check their notes
// locally, so no query ever depends on which notes a wallet owns. A
// per-note lookup, even by shard, would let the node match a wallet's
// queries to the relayed transaction that follows them.
const nullChunk = 256

var (
	nullOpen  = &shard{}
	nullFull  = newChunkIndex()
	nullCount uint64
)

func appendNullifier(nh []byte) {
	nullOpen.data += string(nh)
	nullCount++
	if nullCount%nullChunk == 0 {
		nullFull.Set(outKey(nullCount/nullChunk-1), nullOpen.data)
		nullOpen.data = ""
	}
}

// NullifierCount returns how many nullifiers have been spent.
func NullifierCount() uint64 { return nullCount }

// Nullifiers returns up to count spent nullifiers from start, as
// concatenated hex (64 chars each), in spend order.
func Nullifiers(start, count int) string {
	if start < 0 || count <= 0 || uint64(start) >= nullCount {
		return ""
	}
	if count > maxPage {
		count = maxPage
	}
	out := make([]byte, 0, count*64)
	for i := start; i < start+count && uint64(i) < nullCount; i++ {
		c := nullOpen.data
		if uint64(i)/nullChunk != nullCount/nullChunk {
			c, _ = nullFull.Get(outKey(uint64(i) / nullChunk)).(string)
		}
		off := (i % nullChunk) * 32
		n := len(out)
		out = append(out, make([]byte, 64)...)
		hex.Encode(out[n:], []byte(c[off:off+32]))
	}
	return string(out)
}
