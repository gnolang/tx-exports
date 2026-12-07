package ironhearth_v5

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

func rejectAttachedCoins(cur realm, msg string) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(msg)
	}
}

func requireSingleUgnotSend(sent chain.Coins, errMsg string) int64 {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic(errMsg)
	}
	return sent[0].Amount
}

// Enlist registers or updates the caller's tavern raid class and callsign.
func Enlist(cur realm, classID string, callsign string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can enlist")
	}
	rejectAttachedCoins(cur, "enlist is free: do not attach coins")
	enlistRaider(cur.Previous().Address(), classID, callsign)
}

func collectSiegeTribute(cur realm) {
	height := runtime.ChainHeight()
	if boss.IsCustom && boss.CurrentHP > 0 && height > boss.DeadlineHeight {
		if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
			panic("custom boss siege has expired: call ClaimBossVictory or strike without attaching coins")
		}
		settleSurvivingCustomBoss(height)
		return
	}
	if !boss.IsCustom {
		rejectAttachedCoins(cur, "npc boss strikes are free: do not attach coins")
		return
	}
	caller := cur.Previous().Address()
	if caller == boss.Creator {
		panic("architect cannot attack own custom boss")
	}
	if !cur.Previous().IsUserCall() {
		panic("custom boss siege requires direct user-call with siege tribute")
	}
	tribute := requireSingleUgnotSend(unsafe.OriginSend(), "custom boss siege accepts only ugnot tribute")
	if tribute < SiegeTributeUgnot {
		panic("custom boss siege requires at least 100000ugnot (0.10 GNOT) tribute per strike")
	}
	boss.ChallengerFeePoolUgnot += tribute
	boss.BountyPoolUgnot += tribute
	recordDeposit(tribute)
}

// Strike executes the caller's basic class attack against the active wave Boss.
func Strike(cur realm) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can strike")
	}
	collectSiegeTribute(cur)
	executeAttack(cur.Previous().Address(), false)
}

// SpecialStrike executes the caller's class synergy ability against the active wave Boss.
func SpecialStrike(cur realm) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can use special strike")
	}
	collectSiegeTribute(cur)
	executeAttack(cur.Previous().Address(), true)
}

// ForgeCustomBoss allows an Architect (with 1 token + 1 GNOT) or Patron Charter (2+ GNOT)
// to summon a custom Boss with a locked Defender Stake.
func ForgeCustomBoss(cur realm, name string, archetype string, carapace string, trait string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	stake := requireSingleUgnotSend(unsafe.OriginSend(), "forge custom boss accepts only positive ugnot stake")
	forgeCustomBoss(cur.Previous().Address(), stake, name, archetype, carapace, trait)
}

// ClaimBossVictory settles an expired Custom Boss siege in favor of the Architect.
func ClaimBossVictory(cur realm) int64 {
	if !cur.Previous().IsUser() {
		panic("only user accounts can claim boss victory")
	}
	rejectAttachedCoins(cur, "claim boss victory is free: do not attach coins")
	height := runtime.ChainHeight()
	if !boss.IsCustom {
		panic("no active custom boss siege")
	}
	if height <= boss.DeadlineHeight {
		panic("custom boss siege window has not expired yet")
	}
	return settleSurvivingCustomBoss(height)
}

// FundBounty adds sent ugnot into the active wave Boss bounty chest.
func FundBounty(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	maybeSettleExpiredCustomBoss(runtime.ChainHeight())
	ugnot := requireSingleUgnotSend(unsafe.OriginSend(), "send positive ugnot only to fund bounty")
	boss.BountyPoolUgnot += ugnot
	recordDeposit(ugnot)
	chain.Emit("BountyFunded",
		"sponsor", cur.Previous().Address().String(),
		"wave", strconv.Itoa(boss.Wave),
		"amount_ugnot", strconv.FormatInt(ugnot, 10),
		"pool_ugnot", strconv.FormatInt(boss.BountyPoolUgnot, 10),
	)
}

// ClaimBounty transfers the caller's earned ugnot bounty share using pull-payment safety.
func ClaimBounty(cur realm) int64 {
	if !cur.Previous().IsUser() {
		panic("only user accounts can claim bounty")
	}
	rejectAttachedCoins(cur, "claim bounty is free: do not attach coins")
	caller := cur.Previous().Address()
	key := caller.String()
	profile, ok := raiders.Get(key).(*RaiderProfile)
	if !ok || profile == nil || profile.ClaimableUgnot <= 0 {
		panic("no claimable bounty available")
	}

	payout := profile.ClaimableUgnot
	profile.ClaimableUgnot = 0
	profile.TotalEarnedUgnot += payout
	raiders.Set(key, profile)
	recordWithdrawal(payout)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: payout}})

	chain.Emit("BountyClaimed",
		"raider", key,
		"amount_ugnot", strconv.FormatInt(payout, 10),
	)
	return payout
}

// GetArenaState returns a JSON snapshot of the active Boss, leaderboard, combat log, and chronicles.
func GetArenaState() string {
	return formatArenaJSON()
}

// GetRaiderState returns a JSON snapshot for a specific raider address.
func GetRaiderState(addr string) string {
	return formatRaiderJSON(addr)
}

// GetBossGenome returns a lightweight JSON snapshot of the active Boss's Adaptive DNA genome.
func GetBossGenome() string {
	return formatBossGenomeJSON()
}

// HasRelic allows external Gno realms to verify if a raider unlocked a specific relic badge.
func HasRelic(addr string, relicName string) bool {
	bit := relicBitByName(relicName)
	if bit == 0 {
		return false
	}
	rp, ok := raiders.Get(strings.TrimSpace(addr)).(*RaiderProfile)
	if !ok || rp == nil {
		return false
	}
	return (rp.RelicsMask & bit) != 0
}

// GetRaiderSummary returns a compact composable JSON summary for external Gno realms.
func GetRaiderSummary(addr string) string {
	return formatRaiderSummaryJSON(addr)
}

// GetBossGenomeStruct returns the active Boss's Adaptive DNA genome struct without mutating state.
func GetBossGenomeStruct() BossGenome {
	view := effectiveBossView(boss, runtime.ChainHeight())
	return view.Genome
}

// GetRaiderInfo returns a typed RaiderSummary struct for cross-realm Gno consumers.
func GetRaiderInfo(addr string) (RaiderSummary, bool) {
	return buildRaiderSummary(addr)
}

// Render serves native gnoweb markdown and inline SVG views for the realm.
func Render(path string) string {
	clean := strings.TrimSpace(path)
	switch {
	case clean == "":
		return renderArenaHome()
	case clean == "bosses":
		return renderBosses()
	case clean == "cursed":
		return renderCursedRooms()
	case clean == "plugins":
		return renderPlugins()
	case clean == "audit":
		return renderVaultAudit()
	case clean == "leaderboard":
		return renderLeaderboard()
	case clean == "chronicles":
		return renderChronicles()
	case strings.HasPrefix(clean, "raider/"):
		return renderRaider(strings.TrimPrefix(clean, "raider/"))
	default:
		return renderArenaHome()
	}
}
