package idox_pools

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

type PCVTreasury struct {
	GNSStakingReserve  int64 // Earmarked to acquire & stake $GNS -> $xGNS
	InsuranceReserve   int64 // Liquid multi-asset / ugnot default backstop
	OpsReserve         int64 // AI auditor gas, inference & ecosystem ops
	TotalClientRebates int64 // Cumulative yield rebated to self-funded clients
	GNSFeeBps          int64 // Default: 5000 (50% of protocol fee)
	InsuranceFeeBps    int64 // Default: 3000 (30% of protocol fee)
	OpsFeeBps          int64 // Default: 2000 (20% of protocol fee)
}

var (
	pcv = PCVTreasury{
		GNSFeeBps:       5000,
		InsuranceFeeBps: 3000,
		OpsFeeBps:       2000,
	}
	clientRebates *avl.Tree // poolID string -> int64 claimable ugnot
)

func init() {
	clientRebates = avl.NewTree()
}

func CreateSelfFundedPool(
	cur realm,
	title string,
	locationID string,
	docRef string,
	contractor address,
	baseBudget int64,
	contingencyBps int64,
	maxSinglePayout int64,
	cooldownBlocks int64,
	milestoneTitles []string,
	requiredBadges []string,
	allocations []int64,
) uint64 {
	if baseBudget <= 0 || len(milestoneTitles) == 0 {
		panic("invalid budget or milestones")
	}
	if len(milestoneTitles) != len(requiredBadges) || len(milestoneTitles) != len(allocations) {
		panic("milestone slice length mismatch")
	}
	if contingencyBps < 0 || contingencyBps > 2500 {
		panic("contingencyBps must be between 0 and 2500")
	}

	var allocSum int64
	milestones := make([]*Milestone, len(milestoneTitles))
	for i := range milestoneTitles {
		if allocations[i] <= 0 {
			panic("milestone allocation must be positive")
		}
		allocSum += allocations[i]
		milestones[i] = &Milestone{
			ID:            i,
			Title:         milestoneTitles[i],
			RequiredBadge: requiredBadges[i],
			Allocation:    allocations[i],
		}
	}
	if allocSum != baseBudget {
		panic("milestone allocations must sum to baseBudget")
	}

	contingencyCap := (baseBudget * contingencyBps) / 10000
	totalDeposit := baseBudget + contingencyCap

	originBanker := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	originBanker.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", totalDeposit)})

	id := poolSeq.Next()
	p := &Pool{
		ID:     uint64(id),
		Status: StatusActive,
		Terms: CoreTerms{
			Title:           title,
			LocationID:      locationID,
			DocRef:          docRef,
			LoanClass:       "self_funded_remodel",
			Sponsor:         cur.Previous().Address(),
			Contractor:      contractor,
			BaseBudget:      baseBudget,
			ContingencyCap:  contingencyCap,
			SeniorTarget:    totalDeposit,
			MinSeedTotal:    totalDeposit,
			MaxSinglePayout: maxSinglePayout,
			CooldownBlocks:  cooldownBlocks,
		},
		SeniorSeeded: totalDeposit,
		SeniorShares: avl.NewTree(),
		JuniorShares: avl.NewTree(),
		Claimed:      avl.NewTree(),
		Milestones:   milestones,
		RetainageBps:    1000,
		CreatedBlock: runtime.ChainHeight(),
	}

	pools.Set(id.String(), p)
	chain.Emit(
		"self_funded_pool_created",
		"pool_id", strconv.FormatUint(p.ID, 10),
		"location_id", locationID,
		"deposit_ugnot", strconv.FormatInt(totalDeposit, 10),
	)
	return p.ID
}

func RecordFloatYield(cur realm, poolID uint64, yieldAmount int64, protocolFeeBps int64) (int64, int64) {
	p := getPool(poolID)
	if p.Status != StatusActive {
		panic("pool must be active to accrue float yield")
	}
	if yieldAmount <= 0 || protocolFeeBps < 0 || protocolFeeBps > 5000 {
		panic("invalid yield or protocol fee bps")
	}

	originBanker := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	originBanker.SendCoins(cur.Address(), cur.Address(), chain.Coins{chain.NewCoin("ugnot", yieldAmount)})

	protocolFee := (yieldAmount * protocolFeeBps) / 10000
	clientRebate := yieldAmount - protocolFee

	gnsCut := (protocolFee * pcv.GNSFeeBps) / 10000
	insCut := (protocolFee * pcv.InsuranceFeeBps) / 10000
	opsCut := protocolFee - gnsCut - insCut

	pcv.GNSStakingReserve += gnsCut
	pcv.InsuranceReserve += insCut
	pcv.OpsReserve += opsCut
	pcv.TotalClientRebates += clientRebate

	key := seqid.ID(poolID).String()
	prev := getShare(clientRebates, key)
	clientRebates.Set(key, prev+clientRebate)

	chain.Emit(
		"float_yield_distributed",
		"pool_id", strconv.FormatUint(poolID, 10),
		"client_rebate", strconv.FormatInt(clientRebate, 10),
		"gns_reserve_add", strconv.FormatInt(gnsCut, 10),
		"insurance_add", strconv.FormatInt(insCut, 10),
	)
	return clientRebate, protocolFee
}

func ClaimClientRebate(cur realm, poolID uint64) int64 {
	p := getPool(poolID)
	caller := cur.Previous().Address()
	if caller != p.Terms.Sponsor {
		panic("unauthorized: only sponsor can claim remodel rebate")
	}
	key := seqid.ID(poolID).String()
	rebate := getShare(clientRebates, key)
	if rebate <= 0 {
		panic("no claimable rebate")
	}
	clientRebates.Set(key, int64(0))

	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin("ugnot", rebate)})
	return rebate
}

func RenderPCVTreasury() string {
	out := "## Idox PCV Treasury (Multi-Asset Protection)\n\n"
	out += "| Bucket | Balance (ugnot) | Allocation |\n"
	out += "| :--- | :--- | :--- |\n"
	out += ufmt.Sprintf("| **$GNS -> $xGNS Staking Reserve** | %d | %d%% |\n", pcv.GNSStakingReserve, pcv.GNSFeeBps/100)
	out += ufmt.Sprintf("| **Liquid Insurance Backstop** | %d | %d%% |\n", pcv.InsuranceReserve, pcv.InsuranceFeeBps/100)
	out += ufmt.Sprintf("| **AI Auditor & Ops Reserve** | %d | %d%% |\n", pcv.OpsReserve, pcv.OpsFeeBps/100)
	out += ufmt.Sprintf("| _Cumulative Client Remodel Rebates_ | _%d_ | _Returned to Homeowners_ |\n", pcv.TotalClientRebates)
	return out
}
