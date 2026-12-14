package vael

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// pool is the kingdom's running entropy: every draw stirs in who asked, what
// for, the block height and the block's time (to the nanosecond), so a seed
// is fixed only once its transaction is in a block.
var pool [32]byte

func stir(who address, tag, extra string) [32]byte {
	now := time.Now()
	buf := string(pool[:]) + "|" + who.String() + "|" + tag + "|" + extra + "|" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + strconv.FormatInt(now.UnixNano(), 10) + "|" + itoa(nextRound)
	pool = sha256.Sum256([]byte(buf))
	return pool
}

func seedOf(h [32]byte) uint32 {
	return uint32(h[0])<<24 | uint32(h[1])<<16 | uint32(h[2])<<8 | uint32(h[3])
}

func nowBefore(t time.Time) bool { return time.Now().Before(t) }

// The chronicle: the last lines of what happened in the kingdom, for its page.
const chronicleLen = 30

type entry_ struct {
	At   time.Time
	Text string
}

var chronicle []entry_

func tell(text string) {
	chronicle = append(chronicle, entry_{time.Now(), text})
	if len(chronicle) > chronicleLen {
		chronicle = chronicle[len(chronicle)-chronicleLen:]
	}
}

func emit(typ string, attrs ...string) { chain.Emit(typ, attrs...) }

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func itoa(n int) string     { return strconv.Itoa(n) }
func itoa64(n int64) string { return strconv.FormatInt(n, 10) }
func utoa(n uint32) string  { return strconv.FormatUint(uint64(n), 10) }

func btoa(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// pad makes keys that sort in number order.
func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// get reads a tree entry and whether it was there.
func get(t *avl.Tree, key string) (any, bool) {
	v := t.Get(key)
	return v, v != nil
}
