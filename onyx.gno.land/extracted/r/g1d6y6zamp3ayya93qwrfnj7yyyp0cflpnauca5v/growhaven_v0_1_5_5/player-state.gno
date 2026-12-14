package growhaven_v0_1_5_5

// Named state avoids exceeding the Gno struct field cap.
type playerStateV013 struct {
 dailyNPC dailyNPCState
 stakeBonusDay int64
 stakeCoinPaid int64
 npcBudget npcBudgetState
 fenceNFTs [24]int
 installedFenceIDs [12]int
 activityV013 productionActivityV013
 professionTaskBits int
 rankingOwner address
 rankingEntries [rankCategoryCountV013]rankEntryV013
 operatingWeek int64
 operatingCash int64
 referralRewards referralRewardsV013
}
