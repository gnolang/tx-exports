// Package quests is the RealmCraft quest realm: four one-time quests with
// per-quest requirement checks and rewards granted through the players
// realm (and, for the sect oath, an achievement recorded in the sects
// realm). It also owns the Ashen Guardian combat encounter: a
// deterministic, height-based fight (see FightGuardian) whose victory
// completes the ashen-guardian quest and grants its rewards.
//
// TRUST MODEL (see docs/CONTRACTS.md): CompleteQuest and FightGuardian
// authenticate the player via cur.Previous() (direct user call only).
// Rewards are granted through the players realm's interrealm mutators,
// which verify this realm's PkgPath; the sect-oath achievement goes
// through sects.RecordAchievement, which verifies this realm's PkgPath.
// Completion is marked BEFORE rewards are granted, so a reward failure
// cannot leave a quest claimable twice. Per-quest requirement checks run
// before the mark, so a failed check leaves nothing persisted. A combat
// DEFEAT is not a failure: it returns (false, ...) and persists the spent
// costs and the defeat record instead of panicking.
package quests

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/crafting"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/sects"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

var (
	completed map[address]map[string]bool
	guardian  map[address]types.GuardianRecord
)

func init() {
	completed = make(map[address]map[string]bool)
	guardian = make(map[address]types.GuardianRecord)
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("quests: direct user call required")
	}
	return prev.Address()
}

// markCompleted records a quest as completed for an address, creating
// the per-address completion map on first use. (UP-22: shared by
// CompleteQuest and the guardian victory — the completion mark used to
// be written inline in both places.)
func markCompleted(me address, questID string) {
	if completed[me] == nil {
		completed[me] = make(map[string]bool)
	}
	completed[me][questID] = true
}

// grantRewards grants a quest's standard rewards (XP, spirit, material,
// reputation — each only when positive) through the players realm. One
// call replaces the 3–4 cross-realm reward calls each completion used to
// make (UP-22: the "one reward mutator"). Callers mark the quest
// completed FIRST, then call this, so a reward failure can never leave
// a quest claimable twice.
func grantRewards(cur realm, me address, q types.QuestDef) {
	if q.RewardXP > 0 {
		players.GrantXP(cross(cur), me, q.RewardXP)
	}
	if q.RewardSpirit > 0 {
		players.GrantSpirit(cross(cur), me, q.RewardSpirit)
	}
	if q.RewardMaterial != "" && q.RewardMaterialAmt > 0 {
		players.AddMaterial(cross(cur), me, q.RewardMaterial, q.RewardMaterialAmt)
	}
	if q.RewardReputation != 0 {
		players.AddReputation(cross(cur), me, q.RewardReputation)
	}
}

// CompleteQuest checks one quest's requirements, marks it completed, then
// grants its rewards. It returns a reward summary string.
func CompleteQuest(cur realm, questID string) string {
	me := requireUser(cur)
	// UP-22: one LookupPlayer call instead of HasPlayer + GetPlayer.
	p, ok := players.LookupPlayer(me)
	if !ok {
		panic("quests: no character for this address; call CreateCharacter first")
	}
	q, ok := rules.GetQuest(questID)
	if !ok {
		panic("quests: unknown quest: " + questID)
	}
	if IsCompleted(me, questID) {
		panic("quests: quest already completed")
	}
	// Per-quest requirement checks (nothing is persisted yet).
	switch questID {
	case "first-steps":
		if players.GetMaterial(me, "spirit_herb") < 3 {
			panic("quests: first-steps requires holding at least 3 spirit herbs")
		}
	case "ashen-guardian":
		if p.Stage < types.StageQiGathering {
			panic("quests: ashen-guardian requires Qi Gathering stage")
		}
		// The reward is granted by FightGuardian on victory; CompleteQuest
		// is not a second way to claim it. A victory always marks the
		// quest completed first, so reaching here with a victory is
		// impossible — this check is the documented gate for anyone who
		// has not fought the guardian yet.
		if rec, ok := GetGuardianRecord(me); !ok || rec.Victories < 1 {
			panic("quests: ashen-guardian requires defeating the guardian (call FightGuardian)")
		}
	case "craftsmans-proof":
		// UP-04: CraftCount is exactly equivalent to PlayerHasCrafted
		// (every craft mints exactly one artifact with CraftedBy == me,
		// and Craft increments the counter in the same transaction as
		// the mint) but reads one map entry instead of scanning every
		// artifact ever minted.
		if crafting.CraftCount(me) == 0 {
			panic("quests: craftsmans-proof requires an artifact you crafted")
		}
	case "sect-oath":
		if p.SectID == 0 {
			panic("quests: sect-oath requires sect membership")
		}
	default:
		// Unreachable today (GetQuest validated the ID above), but a
		// future quest added to rules without a case here must never
		// complete requirement-free. (Audit F-07, Phase 2.)
		panic("quests: no requirement check for quest: " + questID)
	}
	// Mark completed FIRST, then grant rewards.
	markCompleted(me, questID)
	grantRewards(cur, me, q)
	if questID == "sect-oath" {
		sects.RecordAchievement(cross(cur), p.SectID, "Oathsworn")
	}
	return rewardSummary(q)
}

// FightGuardian challenges the Ashen Guardian to combat. It returns
// (true, victory message) on a win and (false, defeat message) on a loss
// — the combat OUTCOME never panics. Only validation rejections panic,
// before any mutation: no character, quest already completed (a victory
// already landed), stage below Qi Gathering, spirit below 30, fewer than
// 1 spirit herb, or a fight inside the 15-block cooldown.
//
// Costs are charged BEFORE the roll and persist even on defeat: 30 spirit
// + 1 spirit herb. Power = stage*20 + equipped artifact power +
// equipped defense/2 + total technique levels*10 + equipped spirit
// bonus/5; win chance = rules.GuardianChance(power) against guardian
// power 120. The roll is rules.BreakthroughRoll(height, me, attempts) —
// deterministic and timing-manipulable by design, and retries never
// replay the same roll because the attempt count is part of the input.
// On victory the quest is marked completed FIRST and its rewards granted
// (150 XP, spirit_stone x1, rep +10), and HP is restored to full. On
// defeat the player loses 20 HP, floored so HP never drops below 1
// ("left barely standing") — there is no soft-lock.
func FightGuardian(cur realm) (bool, string) {
	me := requireUser(cur)
	// UP-22: one LookupPlayer call instead of HasPlayer + GetPlayer.
	p, ok := players.LookupPlayer(me)
	if !ok {
		panic("quests: no character for this address; call CreateCharacter first")
	}
	if IsCompleted(me, "ashen-guardian") {
		panic("quests: guardian already defeated; the Ashen Guardian quest is complete")
	}
	if p.Stage < types.StageQiGathering {
		panic("quests: ashen-guardian requires Qi Gathering stage")
	}
	if p.Spirit < rules.GuardianSpiritCost {
		panic("quests: ashen-guardian requires at least " + strconv.FormatInt(rules.GuardianSpiritCost, 10) + " spirit per attempt")
	}
	if players.GetMaterial(me, rules.GuardianHerbID) < rules.GuardianHerbCost {
		panic("quests: ashen-guardian requires at least 1 spirit herb per attempt")
	}
	rec, _ := GetGuardianRecord(me)
	height := runtime.ChainHeight()
	if rec.Attempts > 0 && height-rec.LastAttemptHeight < rules.GuardianCooldownBlocks {
		panic("quests: the guardian is still recovering; wait " + strconv.FormatInt(rules.GuardianCooldownBlocks-(height-rec.LastAttemptHeight), 10) + " more blocks before fighting again")
	}
	// All validation passed: record the attempt, charge the costs, then
	// resolve. Nothing below this point panics for the combat outcome.
	power := GuardianPower(me)
	chance := rules.GuardianChance(power)
	rec.Attempts++
	rec.LastAttemptHeight = height
	if power > rec.BestPower {
		rec.BestPower = power
	}
	// UP-08: no preliminary guardian[me] = rec write here. Both outcome
	// branches below write the full record, so the preliminary write only
	// duplicated it; a panic anywhere reverts the whole tx anyway, so it
	// provided no rollback benefit either.
	players.SpendSpirit(cross(cur), me, rules.GuardianSpiritCost)
	players.ConsumeMaterialFor(cross(cur), me, rules.GuardianHerbID, rules.GuardianHerbCost)
	roll := rules.BreakthroughRoll(height, me, rec.Attempts)
	if roll < chance {
		rec.Victories++
		rec.LastOutcome = "victory"
		guardian[me] = rec
		// Mark completed FIRST, then grant rewards (same order as
		// CompleteQuest), so the reward can never be claimed twice.
		// (UP-22: the shared markCompleted + grantRewards helpers.)
		markCompleted(me, "ashen-guardian")
		q, _ := rules.GetQuest("ashen-guardian")
		players.RestoreHP(cross(cur), me, p.MaxHP)
		grantRewards(cur, me, q)
		return true, "Victory! The Ashen Guardian falls (roll " + strconv.Itoa(roll) + " against " + strconv.Itoa(chance) + "% chance). " + rewardSummary(q) + " The guardian's fall renews you; HP restored to full."
	}
	rec.Defeats++
	rec.LastOutcome = "defeat"
	guardian[me] = rec
	dmg := rules.GuardianDefeatHP
	if p.HP-dmg < 1 {
		dmg = p.HP - 1
	}
	if dmg > 0 {
		players.DamageHP(cross(cur), me, dmg)
	}
	return false, "Defeat. The guardian stands unmoved (roll " + strconv.Itoa(roll) + " against " + strconv.Itoa(chance) + "% chance). You lose " + strconv.FormatInt(dmg, 10) + " HP and limp away; the guardian recovers in " + strconv.FormatInt(rules.GuardianCooldownBlocks, 10) + " blocks."
}

// rewardSummary builds the human-readable reward string for a quest.
func rewardSummary(q types.QuestDef) string {
	var b strings.Builder
	b.WriteString("Quest complete: " + q.Name + "! Rewards: +" +
		strconv.FormatInt(q.RewardXP, 10) + " XP")
	if q.RewardSpirit > 0 {
		b.WriteString(", +" + strconv.FormatInt(q.RewardSpirit, 10) + " spirit")
	}
	if q.RewardMaterial != "" && q.RewardMaterialAmt > 0 {
		b.WriteString(", +" + strconv.FormatInt(q.RewardMaterialAmt, 10) + "x " +
			rules.MaterialName(q.RewardMaterial))
	}
	if q.RewardReputation != 0 {
		b.WriteString(", +" + strconv.FormatInt(q.RewardReputation, 10) + " reputation")
	}
	b.WriteString(".")
	return b.String()
}

// --- reads ---

// GetGuardianRecord returns a copy of a player's Ashen Guardian combat
// record and whether they have ever fought.
func GetGuardianRecord(addr address) (types.GuardianRecord, bool) {
	rec, ok := guardian[addr]
	return rec, ok
}

// GuardianPower computes a player's combat power from live state:
// stage*20 + equipped artifact power + equipped defense/2 + total
// technique levels*10 + equipped spirit bonus/5. Returns 0 for an
// address with no character. Equipped artifacts come from the
// artifacts realm's equipped index (UP-03), not a scan of every
// artifact the player owns.
func GuardianPower(addr address) int64 {
	if !players.HasPlayer(addr) {
		return 0
	}
	p := players.GetPlayer(addr)
	power := int64(p.Stage) * 20
	for _, a := range artifacts.EquippedList(addr) {
		power += a.Power + a.Defense/2 + a.SpiritBonus/5
	}
	// UP-23: sum the learned map directly instead of copying it via
	// LearnedList just to sum it.
	power += int64(techniques.TotalLevels(addr)) * 10
	return power
}

// WinChance returns a player's current win chance against the Ashen
// Guardian in percent (10..90), from live combat power.
func WinChance(addr address) int {
	return rules.GuardianChance(GuardianPower(addr))
}

// IsCompleted reports whether an address has completed a quest.
func IsCompleted(addr address, questID string) bool {
	if m, ok := completed[addr]; ok {
		return m[questID]
	}
	return false
}

// GetQuest returns one quest definition by ID.
func GetQuest(id string) (types.QuestDef, bool) {
	return rules.GetQuest(id)
}

// ListQuests returns all quest definitions in rules order.
func ListQuests() []types.QuestDef {
	return rules.Quests()
}

// CompletedCount returns how many quests an address has completed
// (UP-13: counts the player's own completion map instead of building a
// copied list of IDs just to take its length).
func CompletedCount(addr address) int {
	n := 0
	for _, done := range completed[addr] {
		if done {
			n++
		}
	}
	return n
}

// TotalQuests returns how many quests exist in the catalog.
func TotalQuests() int {
	return len(rules.Quests())
}

// CompletedList returns the IDs of the quests an address has completed,
// in quest-definition order.
func CompletedList(addr address) []string {
	out := []string{}
	for _, q := range rules.Quests() {
		if IsCompleted(addr, q.ID) {
			out = append(out, q.ID)
		}
	}
	return out
}
