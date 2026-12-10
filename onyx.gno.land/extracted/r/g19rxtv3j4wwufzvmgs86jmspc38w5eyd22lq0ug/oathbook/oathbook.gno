package oathbook

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/streak"
)

// CreateOath creates a new staked public commitment and escrows the attached ugnot.
// The caller must attach at least MinStakeUgnot (0.1 GNOT) using only the ugnot denom.
func CreateOath(cur realm, title, desc string, targetCount int, windowHours int, beneficiary address) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) accepted")
	}

	creator := cur.Previous().Address()
	stake := requireUgnotSend(MinStakeUgnot, "stake")

	title = strings.TrimSpace(title)
	desc = strings.TrimSpace(desc)
	if title == "" {
		panic("title cannot be empty")
	}
	if len(title) > MaxTitleLen {
		panic("title exceeds maximum length")
	}
	if len(desc) > MaxDescLen {
		panic("description exceeds maximum length")
	}
	if targetCount < MinTargetCount || targetCount > MaxTargetCount {
		panic("targetCount must be between 1 and 365")
	}
	if windowHours < MinWindowHours || windowHours > MaxWindowHours {
		panic("windowHours must be between 1 and 720")
	}
	if !beneficiary.IsValid() {
		panic("invalid beneficiary address")
	}
	if beneficiary == creator {
		panic("beneficiary cannot be the creator")
	}

	nowUnix := time.Now().Unix()
	windowSecs := int64(windowHours) * 3600
	cooldownSecs := streak.DefaultCooldownSecs(windowSecs)
	tracker, err := streak.NewTracker(targetCount, windowSecs, cooldownSecs, nowUnix)
	if err != nil {
		panic(err.Error())
	}

	nextOathID++
	id := nextOathID

	o := &Oath{
		ID:            id,
		Creator:       creator,
		Beneficiary:   beneficiary,
		Title:         title,
		Description:   desc,
		StakeUgnot:    stake,
		Tracker:       tracker,
		CheckIns:      make([]*CheckInEntry, 0, targetCount),
		Sponsors:      make([]*SponsorEntry, 0),
		Cheers:        make([]*CheerEntry, 0),
		CreatedHeight: runtime.ChainHeight(),
	}

	oaths.Set(formatOathKey(id), o)

	profile := getOrCreateUser(creator)
	profile.OathIDs = append(profile.OathIDs, id)
	profile.CreatedCount++
	profile.TotalStakedUgnot += stake

	totalOaths++
	activeOaths++
	totalEscrowedUgnot += stake
	totalVolumeUgnot += stake

	chain.Emit(
		"OathCreated",
		"id", strconv.FormatUint(id, 10),
		"creator", creator.String(),
		"beneficiary", beneficiary.String(),
		"stake_ugnot", strconv.FormatInt(stake, 10),
		"target_count", strconv.Itoa(targetCount),
		"window_hours", strconv.Itoa(windowHours),
	)

	return id
}

// CheckIn records a verifiable check-in for an active Oath. Only the Oath creator
// may check in, subject to window expiry and anti-spam cooldown rules.
func CheckIn(cur realm, oathID uint64, proofURL, note string) {
	caller := cur.Previous().Address()
	o := mustGetOath(oathID)

	if caller != o.Creator {
		panic("unauthorized: only oath creator can check in")
	}
	if o.Settled {
		panic("oath is already settled")
	}

	proofURL = strings.TrimSpace(proofURL)
	note = strings.TrimSpace(note)
	if proofURL == "" && note == "" {
		panic("check-in requires a proof URL or note")
	}
	if len(proofURL) > MaxURLLen {
		panic("proofURL exceeds maximum length")
	}
	if len(note) > MaxNoteLen {
		panic("note exceeds maximum length")
	}

	nowUnix := time.Now().Unix()
	if err := o.Tracker.RecordCheckIn(nowUnix); err != nil {
		panic(err.Error())
	}

	entry := &CheckInEntry{
		Index:         o.Tracker.Count,
		TimestampUnix: nowUnix,
		BlockHeight:   runtime.ChainHeight(),
		ProofURL:      proofURL,
		Note:          note,
	}
	o.CheckIns = append(o.CheckIns, entry)
	totalCheckIns++

	profile := getOrCreateUser(o.Creator)
	if o.Tracker.BestStreak > profile.BestStreak {
		profile.BestStreak = o.Tracker.BestStreak
	}

	chain.Emit(
		"OathCheckIn",
		"id", strconv.FormatUint(o.ID, 10),
		"creator", o.Creator.String(),
		"count", strconv.Itoa(o.Tracker.Count),
		"target", strconv.Itoa(o.Tracker.TargetCount),
	)

	if o.Tracker.Status == streak.StatusCompleted {
		activeOaths--
		completedOaths++
		chain.Emit(
			"OathCompleted",
			"id", strconv.FormatUint(o.ID, 10),
			"creator", o.Creator.String(),
			"total_pool_ugnot", strconv.FormatInt(o.TotalPoolUgnot(), 10),
		)
	}
}

// Sponsor attaches bonus ugnot to an active Oath's reward pool.
// Anyone can sponsor an active Oath to boost the creator's incentive.
func Sponsor(cur realm, oathID uint64, note string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) accepted")
	}

	sponsor := cur.Previous().Address()
	o := mustGetOath(oathID)

	if o.Settled {
		panic("cannot sponsor a settled oath")
	}
	nowUnix := time.Now().Unix()
	if o.Tracker.EffectiveStatus(nowUnix) != streak.StatusActive {
		panic("can only sponsor an active oath")
	}

	amount := requireUgnotSend(MinSponsorUgnot, "sponsor amount")

	note = strings.TrimSpace(note)
	if len(note) > MaxNoteLen {
		panic("sponsor note exceeds maximum length")
	}

	o.SponsorPoolUgnot += amount
	o.Sponsors = append(o.Sponsors, &SponsorEntry{
		Sponsor:       sponsor,
		AmountUgnot:   amount,
		Note:          note,
		TimestampUnix: nowUnix,
	})

	profile := getOrCreateUser(sponsor)
	profile.TotalSponsoredUgnot += amount

	totalEscrowedUgnot += amount
	totalVolumeUgnot += amount

	chain.Emit(
		"OathSponsored",
		"id", strconv.FormatUint(o.ID, 10),
		"sponsor", sponsor.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
		"new_pool_ugnot", strconv.FormatInt(o.TotalPoolUgnot(), 10),
	)
}

// Cheer appends a public on-chain encouragement message to an Oath.
func Cheer(cur realm, oathID uint64, message string) {
	author := cur.Previous().Address()
	o := mustGetOath(oathID)

	message = strings.TrimSpace(message)
	if message == "" {
		panic("cheer message cannot be empty")
	}
	if len(message) > MaxCheerLen {
		panic("cheer message exceeds maximum length")
	}

	o.Cheers = append(o.Cheers, &CheerEntry{
		Author:        author,
		Message:       message,
		TimestampUnix: time.Now().Unix(),
	})
	totalCheers++

	chain.Emit(
		"OathCheered",
		"id", strconv.FormatUint(o.ID, 10),
		"author", author.String(),
	)
}

// Claim releases 100% of the escrowed stake and sponsor pool back to the Oath
// creator once the streak is Completed, and awards a verified finisher badge.
func Claim(cur realm, oathID uint64) {
	caller := cur.Previous().Address()
	o := mustGetOath(oathID)

	if caller != o.Creator {
		panic("unauthorized: only oath creator can claim")
	}
	if o.Claimed || o.Settled {
		panic("oath already claimed or settled")
	}
	if o.Tracker.Status != streak.StatusCompleted {
		panic("oath is not completed yet")
	}

	payout := o.TotalPoolUgnot()
	nowUnix := time.Now().Unix()

	// Effects before interaction.
	o.Claimed = true
	o.Settled = true
	o.SettledAtUnix = nowUnix

	totalEscrowedUgnot -= payout
	totalClaimedUgnot += payout

	profile := getOrCreateUser(o.Creator)
	profile.CompletedCount++
	profile.TotalClaimedUgnot += payout

	// Interaction: release 100% of pool to creator.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), o.Creator, chain.NewCoins(chain.NewCoin(Denom, payout)))

	chain.Emit(
		"OathClaimed",
		"id", strconv.FormatUint(o.ID, 10),
		"creator", o.Creator.String(),
		"payout_ugnot", strconv.FormatInt(payout, 10),
	)
}

// Expire is a permissionless keeper call that settles an expired Oath once its
// check-in window has lapsed. The entire escrowed pool (stake + sponsor bonus)
// is split 90% to the designated beneficiary and 10% to the keeper caller, with
// exact integer rounding so zero dust remains trapped in the vault.
func Expire(cur realm, oathID uint64) {
	keeper := cur.Previous().Address()
	o := mustGetOath(oathID)

	if o.Settled || o.Claimed {
		panic("oath is already settled")
	}

	nowUnix := time.Now().Unix()
	if err := o.Tracker.MarkExpired(nowUnix); err != nil {
		panic(err.Error())
	}

	totalPool := o.TotalPoolUgnot()
	keeperReward := (totalPool * KeeperBps) / BpsDenominator
	beneficiaryPayout := totalPool - keeperReward // guarantees exact conservation with zero dust

	// Effects before interactions.
	o.Settled = true
	o.SettledAtUnix = nowUnix
	o.Keeper = keeper
	o.KeeperRewardUgnot = keeperReward
	o.BeneficiaryPayoutUgnot = beneficiaryPayout

	activeOaths--
	expiredOaths++
	totalEscrowedUgnot -= totalPool
	totalSlashedUgnot += beneficiaryPayout
	totalKeeperRewardsUgnot += keeperReward

	creatorProfile := getOrCreateUser(o.Creator)
	creatorProfile.ExpiredCount++
	creatorProfile.TotalSlashedUgnot += totalPool

	keeperProfile := getOrCreateUser(keeper)
	keeperProfile.TotalKeeperEarnedUgnot += keeperReward

	// Interactions: disburse exact split from realm escrow vault.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if keeper == o.Beneficiary {
		b.SendCoins(realmAddr, o.Beneficiary, chain.NewCoins(chain.NewCoin(Denom, totalPool)))
	} else {
		if beneficiaryPayout > 0 {
			b.SendCoins(realmAddr, o.Beneficiary, chain.NewCoins(chain.NewCoin(Denom, beneficiaryPayout)))
		}
		if keeperReward > 0 {
			b.SendCoins(realmAddr, keeper, chain.NewCoins(chain.NewCoin(Denom, keeperReward)))
		}
	}

	chain.Emit(
		"OathExpired",
		"id", strconv.FormatUint(o.ID, 10),
		"creator", o.Creator.String(),
		"beneficiary", o.Beneficiary.String(),
		"keeper", keeper.String(),
		"beneficiary_payout_ugnot", strconv.FormatInt(beneficiaryPayout, 10),
		"keeper_reward_ugnot", strconv.FormatInt(keeperReward, 10),
	)
}

// requireUgnotSend validates that the transaction attached exclusively ugnot
// coins meeting the minimum threshold, preventing non-ugnot tokens from being
// accidentally locked in the escrow vault.
func requireUgnotSend(minAmount int64, label string) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic(label + " requires attached ugnot")
	}
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("only ugnot denomination is accepted")
	}
	amt := sent.AmountOf(Denom)
	if amt < minAmount {
		panic(label + " below minimum: need at least " + strconv.FormatInt(minAmount, 10) + "ugnot")
	}
	return amt
}
