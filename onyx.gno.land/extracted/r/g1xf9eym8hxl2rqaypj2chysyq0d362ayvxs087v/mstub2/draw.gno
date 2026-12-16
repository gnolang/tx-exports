package mstub2



// rng is splitmix64: tiny, deterministic and good enough to shuffle.
type rng struct{ state uint64 }

// newRng takes its seed from the block time in nanoseconds, which validators
// fix after the transaction is signed. Callers must be wallets, so a realm
// can't look at the result and undo it. A transaction with several messages
// still can, and each try costs a block: calling Advance on time, as the keeper
// does, leaves no room for that. Validators could influence it too.
func newRng(salt string) *rng { panic("stub") }

func (r *rng) next() uint64 { panic("stub") }

// The list of projects still in play is packed two bytes per id, so a
// thousand projects cost two kilobytes of storage.
func packIDs(ids []int) []byte { panic("stub") }

func aliveCount(b []byte) int       { return len(b) / 2 }
func aliveAt(b []byte, pos int) int { return int(b[pos*2])<<8 | int(b[pos*2+1]) }
