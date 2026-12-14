package fossiltest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"gno.land/p/nt/avl/v0"
)

// Le minimum de 1 ugnot sert seulement aux essais locaux. Le choix d'un
// minimum de production exigerait une nouvelle version du realm.
func checkedAdd(a, b int64) int64 {
	if a < 0 || b < 0 || a > int64(^uint64(0)>>1)-b {
		panic("amount overflow")
	}
	return a + b
}

func checkedPool(count uint64, stake int64) int64 {
	if stake <= 0 || count > uint64(int64(^uint64(0)>>1)/stake) {
		panic("pool overflow")
	}
	return int64(count) * stake
}

func requireNoPayment() {
	if len(unsafe.OriginSend()) != 0 {
		panic("coins not accepted")
	}
}

// L'appelant direct est vérifié par Submit/Commit avant cette lecture de
// l'enveloppe. La balance du realm doit déjà inclure la somme envoyée.
func acceptStake(cur realm, caller address, stake int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != StakeDenom || sent[0].Amount < stake {
		panic("wrong stake payment")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	balance := b.GetCoin(cur.Address(), StakeDenom)
	if balance < lockedTotal || balance-lockedTotal < sent[0].Amount {
		panic("stake not received by realm")
	}
	if extra := sent[0].Amount - stake; extra > 0 {
		b.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin(StakeDenom, extra)})
	}
}

func assertSolvent(cur realm) {
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), StakeDenom) < lockedTotal {
		panic("escrow underfunded")
	}
}

func pay(cur realm, to address, amount int64) {
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).
			SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(StakeDenom, amount)})
	}
}

// resolveEconomy ne parcourt aucun votant. La part du proposant est versée
// immédiatement comme dans le contrat Move ; les gagnants retirent ensuite.
func resolveEconomy(cur realm, claim *Claim) {
	assertSolvent(cur)
	total := checkedPool(claim.Commits, claim.Stake)
	if claim.PoolRemaining != total {
		panic("claim pool inconsistent")
	}
	winners, reward, winnerPayout, proposerPayout, dust := calculateDistribution(
		claim.Commits, claim.Stake, claim.VotesTrue, claim.VotesFalse, claim.Result)
	index, ok := revealIndexes.Get(claimKey(claim.ID)).(*revealIndex)
	if !ok || uint64(index.True.Size()) != claim.VotesTrue ||
		uint64(index.False.Size()) != claim.VotesFalse ||
		uint64(index.All.Size()) != claim.VotesTrue+claim.VotesFalse {
		panic("reveal index inconsistent")
	}
	if dust > 0 {
		var winning *avl.Tree
		switch claim.Result {
		case ResultTrue:
			winning = &index.True
		case ResultFalse:
			winning = &index.False
		case ResultTie:
			winning = &index.All
		default:
			panic("bonus without winners")
		}
		if uint64(winning.Size()) != winners || dust >= int64(winners) {
			panic("winner index inconsistent")
		}
		cutoff, _ := winning.GetByIndex(int(dust - 1))
		claim.BonusCutoff = address(cutoff)
	}
	if lockedTotal < proposerPayout {
		panic("escrow accounting inconsistent")
	}
	claim.Winners = winners
	claim.RewardPerWinner = reward
	claim.WinnerPayout = winnerPayout
	claim.ProposerPayout = proposerPayout
	claim.PoolRemaining = total - proposerPayout
	lockedTotal -= proposerPayout
	pay(cur, claim.Proposer, proposerPayout)
}

func calculateDistribution(commits uint64, stake int64, votesTrue, votesFalse uint64, result string) (winners uint64, reward, winnerPayout, proposerPayout, dust int64) {
	total := checkedPool(commits, stake)
	if votesTrue > ^uint64(0)-votesFalse || votesTrue+votesFalse > commits {
		panic("vote counts inconsistent")
	}
	if votesTrue == 0 && votesFalse == 0 {
		if result != ResultCancelled {
			panic("outcome inconsistent")
		}
		return 0, 0, 0, 0, 0
	}
	switch result {
	case ResultTrue:
		if votesTrue <= votesFalse {
			panic("outcome inconsistent")
		}
		winners = votesTrue
	case ResultFalse:
		if votesFalse <= votesTrue {
			panic("outcome inconsistent")
		}
		winners = votesFalse
	case ResultTie:
		if votesTrue != votesFalse {
			panic("outcome inconsistent")
		}
		winners = votesTrue + votesFalse
	default:
		panic("unknown outcome")
	}
	if winners == 0 || winners > commits {
		panic("winner counts inconsistent")
	}
	losersPool := checkedPool(commits-winners, stake)
	// (losersPool * 3) / 100 sans multiplication qui peut déborder.
	fee := (losersPool/100)*3 + ((losersPool%100)*3)/100
	distributable := losersPool - fee
	reward = distributable / int64(winners)
	dust = distributable - reward*int64(winners)
	proposerPayout = fee
	winnerPayout = checkedAdd(stake, reward)
	if checkedAdd(checkedAdd(checkedPool(winners, winnerPayout), proposerPayout), dust) != total {
		panic("distribution inconsistent")
	}
	return winners, reward, winnerPayout, proposerPayout, dust
}

// ClaimReward rembourse chaque engagement CANCELLED, ou paie un gagnant révélé.
func ClaimReward(cur realm, id uint64) int64 {
	caller := directCaller(cur)
	requireNoPayment()
	claim := mustGet(id)
	if claim.Status != StatusResolved {
		panic("reward not available")
	}
	key := voteKey(id, caller)
	record, ok := votes.Get(key).(VoteRecord)
	if !ok {
		panic("not eligible")
	}
	if record.Claimed {
		panic("already claimed")
	}
	amount := claim.Stake
	limit := claim.Commits
	if claim.Result != ResultCancelled {
		if !record.Revealed || (claim.Result != ResultTie &&
			((claim.Result == ResultTrue && !record.Vote) ||
				(claim.Result == ResultFalse && record.Vote))) {
			panic("not eligible")
		}
		amount = claim.WinnerPayout
		limit = claim.Winners
		if claim.BonusCutoff != "" && caller <= claim.BonusCutoff {
			amount = checkedAdd(amount, 1)
		}
	}
	if amount <= 0 || claim.PoolRemaining < amount ||
		lockedTotal < amount || claim.ClaimsPaid >= limit {
		panic("escrow accounting inconsistent")
	}
	assertSolvent(cur)
	record.Claimed = true
	claim.ClaimsPaid++
	claim.PoolRemaining -= amount
	lockedTotal -= amount
	votes.Set(key, record)
	claims.Set(claimKey(id), claim)
	pay(cur, caller, amount)
	return amount
}

// Les sommes comptables excluent les dons éventuels envoyés au realm sans
// passer par Submit/Commit. Ces dons ne sont jamais distribués par Fossil.
func Accounting(id uint64) (received, distributed, remaining int64) {
	claim := mustGet(id)
	received = checkedPool(claim.Commits, claim.Stake)
	if claim.PoolRemaining < 0 || claim.PoolRemaining > received {
		panic("claim pool inconsistent")
	}
	return received, received - claim.PoolRemaining, claim.PoolRemaining
}

func Escrow() (accounted, balance int64) {
	return lockedTotal, banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(RealmPath), StakeDenom)
}
