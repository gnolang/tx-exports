package hearthescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/escrowkit"
)

// requireLiveRealm ensures the realm capability token belongs to the active
// crossing call frame, blocking stale or forged realm contexts.
func requireLiveRealm(cur realm) {
	if !cur.IsCurrent() {
		panic("hearthescrow: invalid or stale realm context")
	}
}

// requireEOAWithDeposit enforces that coin-accepting entrypoints are called
// directly by an externally owned account (maketx call) with strictly ugnot
// coins meeting the minimum deposit threshold. This prevents confused-deputy
// origin-send theft and traps of unsupported foreign denoms.
func requireEOAWithDeposit(cur realm) (address, int64) {
	requireLiveRealm(cur)
	if !cur.Previous().IsUserCall() {
		panic("hearthescrow: coin deposit requires direct EOA call (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("hearthescrow: deposit must contain ugnot only")
	}
	amt := sent[0].Amount
	if amt < escrowkit.MinQuestDeposit {
		panic("hearthescrow: deposit below 1000 ugnot minimum")
	}
	return cur.Previous().Address(), amt
}

// sendFromVault transfers ugnot out of the realm vault using BankerTypeRealmSend.
// Callers MUST update all internal state BEFORE calling sendFromVault (CEI).
func sendFromVault(cur realm, to address, amount int64) {
	if amount == 0 {
		return
	}
	if amount < 0 {
		panic("hearthescrow: negative payout amount")
	}
	if !to.IsValid() {
		panic("hearthescrow: invalid payout recipient")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// refundContributors distributes a refund pro-rata across every co-sponsor who
// funded the quest, conserving every single ugnot with zero rounding leakage.
func refundContributors(cur realm, q *Quest, totalRefund int64) {
	if totalRefund <= 0 {
		return
	}
	if len(q.Contributors) == 0 {
		sendFromVault(cur, q.Patron, totalRefund)
		return
	}
	if len(q.Contributors) == 1 {
		sendFromVault(cur, q.Contributors[0].Sponsor, totalRefund)
		return
	}
	weights := make([]int64, len(q.Contributors))
	for i, c := range q.Contributors {
		weights[i] = c.AmountUgnot
	}
	shares, err := escrowkit.AllocateProportional(totalRefund, weights)
	if err != nil {
		panic(err.Error())
	}
	for i, share := range shares {
		if share > 0 {
			sendFromVault(cur, q.Contributors[i].Sponsor, share)
		}
	}
}

// VaultAddress returns the canonical on-chain vault address holding escrowed ugnot.
func VaultAddress() address {
	if realmAddr != "" {
		return realmAddr
	}
	return chain.PackageAddress(RealmPkgPath)
}

// VerifySolvency compares the real on-chain bank balance of the realm vault
// against internal totalEscrowedUgnot accounting.
func VerifySolvency() (vaultUgnot int64, accountedEscrow int64, solvent bool) {
	b := banker.NewReadonlyBanker()
	vaultUgnot = b.GetCoin(VaultAddress(), "ugnot")
	accountedEscrow = totalEscrowedUgnot
	return vaultUgnot, accountedEscrow, vaultUgnot >= accountedEscrow
}

// TotalValueLocked returns total ugnot currently locked across active milestones.
func TotalValueLocked() int64 {
	return totalEscrowedUgnot
}

func decQuestCounter(st QuestStatus) {
	switch st {
	case QuestOpen:
		if openQuestCount > 0 {
			openQuestCount--
		}
	case QuestActive:
		if activeQuestCount > 0 {
			activeQuestCount--
		}
	case QuestCompleted:
		if completedQuestCount > 0 {
			completedQuestCount--
		}
	case QuestCancelled:
		if cancelledQuestCount > 0 {
			cancelledQuestCount--
		}
	case QuestExpired:
		if expiredQuestCount > 0 {
			expiredQuestCount--
		}
	}
}

func incQuestCounter(st QuestStatus) {
	switch st {
	case QuestOpen:
		openQuestCount++
	case QuestActive:
		activeQuestCount++
	case QuestCompleted:
		completedQuestCount++
	case QuestCancelled:
		cancelledQuestCount++
	case QuestExpired:
		expiredQuestCount++
	}
}

func transitionQuestStatus(q *Quest, next QuestStatus) {
	if q.Status == next {
		return
	}
	decQuestCounter(q.Status)
	q.Status = next
	incQuestCounter(next)
}
