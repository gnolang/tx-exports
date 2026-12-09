package tankardv3

import (
	"chain"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

func getSettle(mid uint64) *Settle {
	s := settles[mid]
	if s == nil {
		panic(ErrNoSuchMarket)
	}
	return s
}

// Propose names the winning outcome of a closed market. Send a bond between
// 1 and 10 GNOT. If nobody counters within the challenge window, anyone can
// Finalize and the proposer gets the bond back plus a share of the fee.
func Propose(cur realm, mid uint64, outcome int, evidence string) {
	caller := requireUser(cur)
	if caller == admin {
		panic(ErrAdminConflict)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseBetting {
		panic(ErrWrongPhase)
	}
	if now().Before(m.CloseTime) {
		panic(ErrNotClosed)
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		panic(pm.ErrBadOutcome)
	}
	bond := sentUgnot()
	if bond < ProposeBond || bond > MaxProposeBond {
		panic(ErrBadBond)
	}
	s.Phase = PhaseClaims
	s.Claims = append(s.Claims, Step{By: caller, Outcome: outcome, Bond: bond, At: nowUnix(), Note: cleanNote(evidence)})
	pushEvent("proposed", mid, caller, m.Outcomes[outcome].Name)
	chain.Emit("ResultProposed", "market", uitoa(mid), "proposer", caller.String(), "outcome", m.Outcomes[outcome].Name)
}

// Dispute counters the latest claim inside its window. It must name a
// different outcome than the latest claim and send exactly double its bond.
// The window restarts. After MaxClaims claims the barkeep rules.
func Dispute(cur realm, mid uint64, outcome int, evidence string) {
	caller := requireUser(cur)
	if caller == admin {
		panic(ErrAdminConflict)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseClaims {
		panic(ErrWrongPhase)
	}
	last := s.Claims[len(s.Claims)-1]
	if nowUnix() >= last.At+s.ChallengeSecs {
		panic(ErrWindowOver)
	}
	if caller == last.By {
		panic(ErrSelfDispute)
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		panic(pm.ErrBadOutcome)
	}
	if outcome == last.Outcome {
		panic(ErrSameOutcome)
	}
	if sentUgnot() != 2*last.Bond {
		panic(ErrBadCounter)
	}
	s.Claims = append(s.Claims, Step{By: caller, Outcome: outcome, Bond: 2 * last.Bond, At: nowUnix(), Note: cleanNote(evidence)})
	if len(s.Claims) >= MaxClaims {
		s.Phase = PhaseCourt
	}
	pushEvent("disputed", mid, caller, m.Outcomes[outcome].Name)
	chain.Emit("ResultDisputed", "market", uitoa(mid), "disputer", caller.String(), "outcome", m.Outcomes[outcome].Name, "round", itoa(int64(len(s.Claims))))
}

// Finalize settles a market whose latest claim went unchallenged for the
// whole window. Anyone can call it. The last standing outcome wins.
func Finalize(cur realm, mid uint64) {
	requireUser(cur)
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseClaims {
		panic(ErrWrongPhase)
	}
	last := s.Claims[len(s.Claims)-1]
	if nowUnix() < last.At+s.ChallengeSecs {
		panic(ErrWindowOpen)
	}
	settleClaims(cur, m, s, last.Outcome, last.Note)
}

// Rule is the barkeep's last word once MaxClaims claims are on the table.
// Claims on the ruled outcome win every other claim's bond, pro rata to bond.
// If the ruling matches no claim, all bonds go to the house.
func Rule(cur realm, mid uint64, outcome int, note string) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseCourt {
		panic(ErrWrongPhase)
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		panic(pm.ErrBadOutcome)
	}
	note = cleanNote(note)
	s.Ruling = note
	settleClaims(cur, m, s, outcome, note)
}

// RuleVoid lets the barkeep cancel a market in court (bad question, no
// answer). Stakes become refundable and every bond is returned.
func RuleVoid(cur realm, mid uint64, reason string) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseCourt {
		panic(ErrWrongPhase)
	}
	s.Ruling = cleanNote(reason)
	voidMarket(cur, m, s, s.Ruling)
	refundClaims(cur, s)
	pay(cur, s.Creator, s.CreatorBond)
}

// VoidExpired cancels a market nobody settled. Anyone can call it:
//   - no proposal within 7 days of close: stakes refundable, the creator
//     forfeits the bond to the house;
//   - a court case the barkeep left unruled for 14 days: stakes refundable
//     and every bond returned.
// Funds can never be stuck.
func VoidExpired(cur realm, mid uint64) {
	requireUser(cur)
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open {
		panic(ErrWrongPhase)
	}
	switch s.Phase {
	case PhaseBetting:
		if nowUnix() < m.CloseTime.Unix()+VoidGrace {
			panic(ErrTooEarlyVoid)
		}
		voidMarket(cur, m, s, "No result was proposed in time. Stakes refunded.")
		treasuryTotal += s.CreatorBond
	case PhaseCourt:
		if nowUnix() < s.Claims[len(s.Claims)-1].At+CourtGrace {
			panic(ErrTooEarlyVoid)
		}
		voidMarket(cur, m, s, "The court did not rule in time. Stakes refunded.")
		refundClaims(cur, s)
		pay(cur, s.Creator, s.CreatorBond)
	default:
		panic(ErrWrongPhase)
	}
}

func refundClaims(cur realm, s *Settle) {
	for _, c := range s.Claims {
		pay(cur, c.By, c.Bond)
	}
}

// settleClaims resolves the market on outcome and pays the bonds. Claims on
// the winning outcome get their bond back plus a pro-rata share of every
// losing bond. The first such claimant is the solver and earns the fee cut.
func settleClaims(cur realm, m *pm.Market, s *Settle, outcome int, note string) {
	solver := admin
	var winBonds, loseBonds int64
	found := false
	for _, c := range s.Claims {
		if c.Outcome == outcome {
			winBonds += c.Bond
			if !found {
				solver = c.By
				found = true
			}
		} else {
			loseBonds += c.Bond
		}
	}
	settle(cur, m, s, outcome, note, solver)
	if m.Status == pm.Void { // stranded pot: nobody staked on the winner
		refundClaims(cur, s)
		return
	}
	if winBonds == 0 {
		treasuryTotal += loseBonds
		return
	}
	var paid int64
	for _, c := range s.Claims {
		if c.Outcome != outcome {
			continue
		}
		share := loseBonds * c.Bond / winBonds
		paid += share
		pay(cur, c.By, c.Bond+share)
	}
	treasuryTotal += loseBonds - paid
}

// settle resolves the market on outcome. The 2% fee on the losing pool is
// split: a quarter to the creator, a quarter to the solver (the side that
// settled it correctly), the rest to the house. The creator bond comes back.
// A winning outcome nobody staked on would strand the pot, so it voids.
func settle(cur realm, m *pm.Market, s *Settle, outcome int, note string, solver address) {
	if m.Outcomes[outcome].Pool == 0 {
		voidMarket(cur, m, s, "Nobody staked on the winning outcome. Stakes refunded.")
		pay(cur, s.Creator, s.CreatorBond)
		return
	}
	fee := m.Resolve(outcome, note)
	creatorCut := fee / 4
	solverCut := fee / 4
	treasuryTotal += fee - creatorCut - solverCut
	pay(cur, s.Creator, s.CreatorBond+creatorCut)
	pay(cur, solver, solverCut)
	s.Phase = PhaseFinal
	pushEvent("resolved", m.ID, solver, m.Outcomes[outcome].Name)
	chain.Emit("MarketResolved", "market", uitoa(m.ID), "outcome", m.Outcomes[outcome].Name, "fee", itoa(fee))
}

func voidMarket(cur realm, m *pm.Market, s *Settle, reason string) {
	m.Status = pm.Void
	m.ResolutionNote = reason
	s.Phase = PhaseFinal
	pushEvent("void", m.ID, s.Creator, reason)
	chain.Emit("MarketVoided", "market", uitoa(m.ID), "reason", reason)
}
