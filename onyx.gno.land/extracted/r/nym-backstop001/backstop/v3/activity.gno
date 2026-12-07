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
	Amount int64  // for "withdraw": what Backstop actually debited
	Ref    uint64 // policy or request id, when relevant
	// Reported is what the vault reported for a "withdraw". When it is more
	// than Amount, the vault reported coins the signer never had in Backstop's
	// ledger, and only Amount was debited (SPEC §7.2 step 7).
	Reported int64
}

const recentMax = 12

// note appends to the feed. It must never panic: OnWithdraw calls it.
func (l *Listing) note(kind string, who address, amount int64, ref uint64) {
	l.push(Activity{Height: runtime.ChainHeight(), At: time.Now(), Kind: kind, Who: who, Amount: amount, Ref: ref})
}

// noteWithdraw records a withdrawal hook: the debit, and the reported amount
// when the vault reported more than the signer's balance.
func (l *Listing) noteWithdraw(who address, debit, reported int64) {
	l.push(Activity{Height: runtime.ChainHeight(), At: time.Now(), Kind: "withdraw", Who: who, Amount: debit, Reported: reported})
}

func (l *Listing) push(a Activity) {
	if len(l.Recent) >= recentMax {
		// Copy rather than re-slice so the stored array doesn't keep growing.
		l.Recent = append([]Activity{}, l.Recent[len(l.Recent)-recentMax+1:]...)
	}
	l.Recent = append(l.Recent, a)
}
