package michihack

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"time"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
)

// rng is splitmix64: tiny, deterministic and good enough to shuffle.
type rng struct{ state uint64 }

// newRng takes its seed from the block time in nanoseconds, which validators
// fix after the transaction is signed. Callers must be wallets, so a realm
// can't look at the result and undo it. A transaction with several messages
// still can, and each try costs a block: calling Advance on time, as the keeper
// does, leaves no room for that. Validators could influence it too.
func newRng(salt string) *rng {
	h := sha256.Sum256([]byte(strconv.FormatInt(time.Now().UnixNano(), 10) + "|" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + salt))
	return &rng{state: binary.BigEndian.Uint64(h[:8])}
}

func (r *rng) next() uint64 {
	r.state += 0x9e3779b97f4a7c15
	return kit.Mix(r.state)
}

// The list of projects still in play is packed two bytes per id, so a
// thousand projects cost two kilobytes of storage.
func packIDs(ids []int) []byte {
	out := make([]byte, 0, len(ids)*2)
	for _, id := range ids {
		out = append(out, byte(id>>8), byte(id))
	}
	return out
}

func aliveCount(b []byte) int       { return len(b) / 2 }
func aliveAt(b []byte, pos int) int { return int(b[pos*2])<<8 | int(b[pos*2+1]) }
