package tankardv2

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

// Propose names the winning outcome of a closed market. Send a bond (at least
// 1 GNOT). If nobody disputes within the challenge window, anyone can
// Finalize and the proposer gets the bond back plus a share of the fee.
func Propose(cur realm, mid uint64, outcome int, evidence string) {
	caller := requireUser(cur)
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
	if bond < ProposeBond {
		panic(ErrBadBond)
	}
	s.Phase = PhaseProposed
	s.Proposer = caller
	s.ProposedOutcome = outcome
	s.ProposedAt = nowUnix()
	s.ProposeNote = cleanNote(evidence)
	s.ProposerBond = bond
	pushEvent("proposed", mid, caller, m.Outcomes[outcome].Name)
	chain.Emit("ResultProposed", "market", uitoa(mid), "proposer", caller.String(), "outcome", m.Outcomes[outcome].Name)
}

// Dispute challenges a proposal inside the window. Send a counter-bond at
// least as large as the proposer's. The court then rules.
func Dispute(cur realm, mid uint64, outcome int, evidence string) {
	caller := requireUser(cur)
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseProposed {
		panic(ErrWrongPhase)
	}
	if nowUnix() >= s.ProposedAt+s.ChallengeSecs {
		panic(ErrWindowOver)
	}
	if caller == s.Proposer {
		panic(ErrSelfDispute)
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		panic(pm.ErrBadOutcome)
	}
	if outcome == s.ProposedOutcome {
		panic(ErrSameOutcome)
	}
	bond := sentUgnot()
	if bond < s.ProposerBond {
		panic(ErrBadBond)
	}
	s.Phase = PhaseDisputed
	s.Disputer = caller
	s.DisputedOutcome = outcome
	s.DisputedAt = nowUnix()
	s.DisputeNote = cleanNote(evidence)
	s.DisputerBond = bond
	pushEvent("disputed", mid, caller, m.Outcomes[outcome].Name)
	chain.Emit("ResultDisputed", "market", uitoa(mid), "disputer", caller.String(), "outcome", m.Outcomes[outcome].Name)
}

// Finalize settles an undisputed proposal once the challenge window is over.
// Anyone can call it.
func Finalize(cur realm, mid uint64) {
	requireUser(cur)
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseProposed {
		panic(ErrWrongPhase)
	}
	if nowUnix() < s.ProposedAt+s.ChallengeSecs {
		panic(ErrWindowOpen)
	}
	settle(cur, m, s, s.ProposedOutcome, s.ProposeNote, s.Proposer)
	pay(cur, s.Proposer, s.ProposerBond)
}

// Rule is the court's decision on a disputed market. outcome must be a valid
// outcome index. The winning side of the dispute takes both bonds; if the
// court rules for neither side, both bonds go to the house.
func Rule(cur realm, mid uint64, outcome int, note string) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseDisputed {
		panic(ErrWrongPhase)
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		panic(pm.ErrBadOutcome)
	}
	note = cleanNote(note)
	s.Ruling = note
	bonds := s.ProposerBond + s.DisputerBond
	switch outcome {
	case s.ProposedOutcome:
		settle(cur, m, s, outcome, note, s.Proposer)
		pay(cur, s.Proposer, bonds)
	case s.DisputedOutcome:
		settle(cur, m, s, outcome, note, s.Disputer)
		pay(cur, s.Disputer, bonds)
	default:
		settle(cur, m, s, outcome, note, admin)
		treasuryTotal += bonds
	}
}

// RuleVoid lets the court cancel a disputed market (bad question, no
// answer). Stakes become refundable and both bonds are returned.
func RuleVoid(cur realm, mid uint64, reason string) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	m := getMarket(mid)
	s := getSettle(mid)
	if m.Status != pm.Open || s.Phase != PhaseDisputed {
		panic(ErrWrongPhase)
	}
	s.Ruling = cleanNote(reason)
	voidMarket(cur, m, s, s.Ruling)
	pay(cur, s.Proposer, s.ProposerBond)
	pay(cur, s.Disputer, s.DisputerBond)
	pay(cur, s.Creator, s.CreatorBond)
}

// VoidExpired cancels a market nobody settled. Anyone can call it:
//   - no proposal within 7 days of close: stakes refundable, the creator
//     forfeits the bond to the house (they owed the market a settlement);
//   - a dispute the court left unruled for 14 days: stakes refundable and
//     every bond returned.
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
	case PhaseDisputed:
		if nowUnix() < s.DisputedAt+CourtGrace {
			panic(ErrTooEarlyVoid)
		}
		voidMarket(cur, m, s, "The court did not rule in time. Stakes refunded.")
		pay(cur, s.Proposer, s.ProposerBond)
		pay(cur, s.Disputer, s.DisputerBond)
		pay(cur, s.Creator, s.CreatorBond)
	default:
		panic(ErrWrongPhase)
	}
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
