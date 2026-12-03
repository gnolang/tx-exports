package backstop

import (
	"chain/runtime"
	"time"
)

// Activity is one line of a vault's recent-activity feed. Render cannot read
// chain events, so each listing keeps its last few notable actions.
type Activity struct {
	Height int64
	At     time.Time
	Kind   string // deposit, withdraw, supply, exit, cover, trigger, claim, settle
	Who    address
	Amount int64
	Ref    uint64 // policy or request id, when relevant
}

const recentMax = 12

// note appends to the feed. It must never panic: OnWithdraw calls it.
func (l *Listing) note(kind string, who address, amount int64, ref uint64) {
	a := Activity{Height: runtime.ChainHeight(), At: time.Now(), Kind: kind, Who: who, Amount: amount, Ref: ref}
	if len(l.Recent) >= recentMax {
		// Copy rather than re-slice so the stored array doesn't keep growing.
		l.Recent = append([]Activity{}, l.Recent[len(l.Recent)-recentMax+1:]...)
	}
	l.Recent = append(l.Recent, a)
}
