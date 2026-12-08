package markets

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/shares/v1"
	"gno.land/r/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/court/v1"
	"gno.land/r/sys/users"
)

func (m *market) factMet() bool {
	switch m.fact.kind {
	case FactUsersAtLeast:
		return int64(users.GetReadonlyAddrStore().Size()) >= m.fact.threshold
	case FactHeightAtLeast:
		return runtime.ChainHeight() >= m.fact.threshold
	case FactBalanceAtLeast:
		return banker.NewReadonlyBanker().GetCoin(address(m.fact.target), "ugnot") >= m.fact.threshold
	case FactMarketYes:
		id, _ := strconv.ParseUint(m.fact.target, 10, 64)
		return get(id).result == shares.ResYes
	}
	return false
}

func Observe(cur realm, id uint64) {
	requireNoPayment(cur)
	m := get(id)
	if m.kind != KindFact || m.result != shares.Unresolved || time.Now().Unix() >= m.closes {
		panic("observation unavailable")
	}
	if !m.factMet() {
		panic("condition not met")
	}
	m.resolve(shares.ResYes)
	send(cur, cur.Previous().Address(), m.takeReward())
}

func FinalizeFact(cur realm, id uint64) {
	requireNoPayment(cur)
	m := get(id)
	if m.kind != KindFact || m.result != shares.Unresolved || time.Now().Unix() < m.closes {
		panic("fact cannot be finalized")
	}
	m.resolve(shares.ResNo)
	send(cur, m.creator, m.takeReward())
}

func (m *market) takeReward() int64 {
	amount := m.observerReward
	m.observerReward = 0
	return amount
}

func Propose(cur realm, id uint64, outcome int, reason string) {
	runtime.AssertOriginCall()
	m := get(id)
	now := time.Now().Unix()
	if m.kind != KindJury || m.result != shares.Unresolved || m.proposed != 0 ||
		now < m.closes || now >= m.closes+m.jury.propose {
		panic("proposal window closed")
	}
	if outcome != shares.ResYes && outcome != shares.ResNo {
		panic("proposal must be YES or NO")
	}
	if !validText(reason, 1024) || received(cur) != m.jury.bond {
		panic("proposal needs evidence and the exact bond")
	}
	m.proposer, m.proposed, m.reason = cur.Previous().Address(), outcome, reason
	m.challengeEnd = now + m.jury.challenge
}

func Dispute(cur realm, id uint64) {
	runtime.AssertOriginCall()
	m := get(id)
	challenger := cur.Previous().Address()
	if m.kind != KindJury || m.result != shares.Unresolved || m.proposed == 0 ||
		m.caseID != 0 || time.Now().Unix() >= m.challengeEnd || challenger == m.proposer {
		panic("challenge unavailable")
	}
	if received(cur) != m.jury.bond {
		panic("exact challenge bond required")
	}
	conflicts := append(m.ledger.Holders(), m.creator, m.proposer, challenger)
	m.caseID = court.OpenCase(cross(cur), m.question, m.rulesHash, conflicts, m.opens, m.jury.commit, m.jury.reveal, m.jury.quorum)
	m.disputer = challenger
}

func FinalizeJury(cur realm, id uint64) {
	requireNoPayment(cur)
	m := get(id)
	if m.kind != KindJury || m.result != shares.Unresolved {
		panic("jury settlement unavailable")
	}
	if m.finishWithoutCourt(cur, time.Now().Unix()) {
		return
	}
	if time.Now().Unix() >= m.hardDeadline() {
		m.finishExpiredDispute(cur)
		return
	}
	court.Finalize(cross(cur), m.caseID)
	m.payRuling(cur)
}

func (m *market) finishWithoutCourt(cur realm, now int64) bool {
	if m.proposed == 0 {
		if now < m.closes+m.jury.propose {
			panic("proposal window open")
		}
		m.resolve(shares.ResInvalid)
		return true
	}
	if m.caseID == 0 {
		if now < m.challengeEnd {
			panic("challenge window open")
		}
		m.resolve(m.proposed)
		send(cur, m.proposer, m.jury.bond)
		return true
	}
	return false
}

func (m *market) payRuling(cur realm) {
	done, decisive, ruling, majority := court.Result(m.caseID)
	if !done {
		panic("waiting for the court")
	}
	if !decisive {
		m.refundDispute(cur)
		return
	}
	m.resolve(ruling)
	winner := m.disputer
	if ruling == m.proposed {
		winner = m.proposer
	}
	count := int64(len(majority))
	for _, a := range majority {
		send(cur, a, m.jury.bond/count)
	}
	send(cur, winner, m.jury.bond+m.jury.bond%count)
}

func (m *market) refundDispute(cur realm) {
	m.resolve(shares.ResInvalid)
	send(cur, m.proposer, m.jury.bond)
	send(cur, m.disputer, m.jury.bond)
}

func (m *market) hardDeadline() int64 {
	j := m.jury
	return m.closes + j.propose + j.challenge + j.commit + j.reveal + 86400
}

// ForceInvalid recovers a timed-out unresolved dispute without depending on
// a court state change. A ruling already finalized in court remains binding.
func ForceInvalid(cur realm, id uint64) {
	requireNoPayment(cur)
	m := get(id)
	now := time.Now().Unix()
	if m.kind != KindJury || m.result != shares.Unresolved || now < m.hardDeadline() {
		panic("backstop unavailable")
	}
	if m.finishWithoutCourt(cur, now) {
		return
	}
	m.finishExpiredDispute(cur)
}

func (m *market) finishExpiredDispute(cur realm) {
	finalized := court.FinalizedAt(m.caseID)
	if finalized != 0 && finalized < m.hardDeadline() {
		m.payRuling(cur)
		return
	}
	m.refundDispute(cur)
}

func (m *market) resolve(result int) {
	m.ledger.Credit(m.creator, shares.Yes, m.pool.X)
	m.ledger.Credit(m.creator, shares.No, m.pool.Y)
	m.pool.X, m.pool.Y = 0, 0
	m.checkConservation()
	m.ledger.Resolve(result)
	m.result = result
	settledCount++
}

func Redeem(cur realm, id uint64) int64 {
	requireNoPayment(cur)
	m := get(id)
	a := cur.Previous().Address()
	amount := m.ledger.Payout(a)
	send(cur, a, amount)
	return amount
}
