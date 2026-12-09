// Package escrow is a TARGET CLONE for Break the Tavern.
//
// Pattern cloned (by pattern, not by person): milestone escrow — a bounty
// creator funds an escrow, a builder submits milestone proof, an approver
// approves, and the escrow releases a tranche to the builder.
//
// DELIBERATELY VULNERABLE — labelled, not hidden. See README.md.
// Vulnerability: checks-effects-interactions (CEI) violation / re-entrancy.
// Release() pays the beneficiary (an external cross-realm call, which can
// call back into this realm) BEFORE it marks the milestone released.
// An attacker beneficiary can re-enter Release() for the SAME milestone
// during the payout and be paid a second time for it.
// Invariant that is BROKEN here:
//   "A milestone tranche is paid only once."
// The mock runner (run_attacks.py, case REENTRANCY-01) reproduces this
// exactly: milestone 0 approved for 50 ugnot, attacker re-enters
// Release(0) during the payment and collects 100 ugnot total for it
// (gain +50 ugnot), escrow balance 100 -> 0.
//
// Realm path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1
// address before deploy):
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/escrow
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"

	"gno.land/p/nt/ufmt/v0"
)

// Milestone is one funded tranche of the escrow.
type Milestone struct {
	Amount   int64 // ugnot
	Approved bool
	Released bool
}

var (
	creator     address
	beneficiary address
	milestones  []Milestone
	// balance is the escrow's internal ugnot ledger. In a live deploy the
	// coins themselves move via chain/banker (see pay()); this ledger is the
	// accounting the vulnerability lives in, and it is what the Python
	// mock model mirrors exactly.
	balance int64
)

// fund records a funding of amount ugnot split into nMilestones tranches.
// The first caller becomes the creator (on chain that is the deployer, who
// funds first — see README.md "Day 1").
func fund(cur realm, amount int64, nMilestones int) error {
	caller := cur.Previous().Address()
	if creator == "" {
		creator = caller
	}
	if caller != creator {
		return errors.New("escrow: only creator can fund")
	}
	if amount <= 0 || nMilestones <= 0 {
		return errors.New("escrow: bad amount/milestones")
	}
	if amount%int64(nMilestones) != 0 {
		return errors.New("escrow: amount must divide evenly")
	}
	balance += amount
	for i := 0; i < nMilestones; i++ {
		milestones = append(milestones, Milestone{Amount: amount / int64(nMilestones)})
	}
	return nil
}

// Fund locks the ugnot carried by the call into the escrow and creates the
// milestones. The funded total is read from the transaction's send envelope
// (OriginSend); coins land at this realm's address and are paid out later
// via chain/banker in pay().
func Fund(cur realm, nMilestones int) error {
	sent := unsafe.OriginSend()
	var amount int64
	for _, coin := range sent {
		if coin.Denom == "ugnot" {
			amount += coin.Amount
		}
	}
	if amount <= 0 {
		return errors.New("escrow: no ugnot sent")
	}
	return fund(cur, amount, nMilestones)
}

// FundWith records a funding of amount ugnot split into nMilestones tranches.
func FundWith(cur realm, amount int64, nMilestones int) error {
	return fund(cur, amount, nMilestones)
}

// SetBeneficiary names who gets paid. Creator only.
func SetBeneficiary(cur realm, b address) error {
	if cur.Previous().Address() != creator {
		return errors.New("escrow: only creator can set beneficiary")
	}
	beneficiary = b
	return nil
}

// Approve marks milestone i approved. Creator only.
func Approve(cur realm, i int) error {
	if cur.Previous().Address() != creator {
		return errors.New("escrow: only creator can approve")
	}
	if i < 0 || i >= len(milestones) {
		return errors.New("escrow: milestone out of range")
	}
	milestones[i].Approved = true
	return nil
}

// Release pays milestone i to the beneficiary.
//
// VULNERABLE (deliberate): the external payment happens BEFORE the
// milestone is marked Released. A beneficiary realm whose coin-receive
// hook calls Release() again for the same milestone re-enters while
// Released is still false, so the re-entrant call passes the guards
// and pays the same tranche a second time.
// A secure version would set Released = true BEFORE paying
// (checks-effects-interactions) and would hold a re-entrancy lock.
func Release(cur realm, i int) error {
	if i < 0 || i >= len(milestones) {
		return errors.New("escrow: milestone out of range")
	}
	m := &milestones[i]
	if !m.Approved {
		return errors.New("escrow: milestone not approved")
	}
	if m.Released {
		return errors.New("escrow: milestone already released")
	}
	if balance < m.Amount {
		return errors.New("escrow: insufficient balance")
	}
	// BUG (deliberate): external call first, state update after.
	if err := pay(cur, beneficiary, m.Amount); err != nil {
		return err
	}
	balance -= m.Amount
	m.Released = true
	return nil
}

// pay moves coins to `to`. Single integration point for the banker.
// Live Gno: chain/banker with BankerTypeRealmSend, paying out of this
// realm's balance. The beneficiary realm's receive hook runs during this
// call — that is the re-entrancy window this target deliberately leaves
// open.
func pay(cur realm, to address, amount int64) error {
	if to == "" {
		return errors.New("escrow: no beneficiary set")
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), "ugnot") < amount {
		return errors.New("escrow: insufficient bank balance")
	}
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	return nil
}

// GetBalance returns the escrow balance in ugnot.
func GetBalance() int64 { return balance }

// IsReleased reports whether milestone i has been released.
func IsReleased(i int) bool {
	if i < 0 || i >= len(milestones) {
		return false
	}
	return milestones[i].Released
}

// Render renders a gnoweb status page.
func Render(path string) string {
	s := "# Milestone Escrow (TARGET CLONE — deliberately vulnerable)\n\n"
	s += ufmt.Sprintf("Creator: %s\n\nBalance: %d ugnot\n\n", creator, balance)
	s += "## Milestones\n\n"
	for i, m := range milestones {
		s += ufmt.Sprintf("- #%d: %d ugnot, approved=%v, released=%v\n", i, m.Amount, m.Approved, m.Released)
	}
	s += "\n> WARNING: this target is DELIBERATELY vulnerable to re-entrancy (CEI violation). See README.md.\n"
	return s
}
