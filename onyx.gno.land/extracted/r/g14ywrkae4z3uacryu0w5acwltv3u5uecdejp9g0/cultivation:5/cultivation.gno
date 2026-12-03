// Package cultivation is the RealmCraft cultivation realm: meditate to gain
// XP and spirit, and attempt breakthroughs to higher stages.
//
// TRUST MODEL (see docs/CONTRACTS.md): user-facing functions authenticate
// the player via cur.Previous() (direct user call only). All player state
// is mutated through the players realm's interrealm mutators, which verify
// that the immediate caller realm is this realm. This realm trusts players
// to hold the true character record, and players trusts this realm to pass
// the true user address it authenticated itself.
package cultivation

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

var lastCultivate map[address]int64

func init() {
	lastCultivate = make(map[address]int64)
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("cultivation: direct user call required")
	}
	return prev.Address()
}

// mustHaveCharacter returns the caller's player record, panicking if they
// have no character yet. (UP-22: one LookupPlayer call instead of
// HasPlayer + GetPlayer.)
func mustHaveCharacter(me address) types.Player {
	p, ok := players.LookupPlayer(me)
	if !ok {
		panic("cultivation: no character for this address; call CreateCharacter first")
	}
	return p
}

// Cultivate meditates for one session: +CultivateXP XP and up to
// +CultivateSpirit spirit (capped at MaxSpirit), at most once every
// 5 blocks. The reply reports the spirit actually gained (UP-17): a
// player at full spirit gains +0, not +5.
func Cultivate(cur realm) string {
	me := requireUser(cur)
	// Existence only — no full-record fetch just to check it (UP-11).
	// The batched ApplyCultivate below re-validates with mustExist.
	if !players.HasPlayer(me) {
		panic("cultivation: no character for this address; call CreateCharacter first")
	}
	now := runtime.ChainHeight()
	if last, ok := lastCultivate[me]; ok && now-last < rules.CultivateCooldownBlocks {
		panic("cultivation: still recovering; wait " + strconv.FormatInt(rules.CultivateCooldownBlocks-(now-last), 10) + " more blocks before cultivating again")
	}
	// UP-11: one player-record write (was GrantXP + GrantSpirit, two
	// mutations, plus a full-record fetch above that discarded the copy).
	gained := players.ApplyCultivate(cross(cur), me, rules.CultivateXP, rules.CultivateSpirit)
	lastCultivate[me] = now
	// UP-22: the gains come from the rule constants, not literals.
	return "You breathe in the mountain air and cultivate. +" + strconv.FormatInt(rules.CultivateXP, 10) + " XP, +" + strconv.FormatInt(gained, 10) + " spirit."
}

// Breakthrough attempts to ascend to the next stage.
//
// Unmet requirements (XP, spirit, material) panic with a clear message and
// NO state change. A failed roll (roll >= chance) does NOT panic: it spends
// only spirit, grants +5 XP of insight, records the failure, and returns
// (false, ...). A successful roll spends XP, spirit and the material (if
// any), advances the stage, records the success, and returns (true, ...).
func Breakthrough(cur realm) (bool, string) {
	me := requireUser(cur)
	p := mustHaveCharacter(me)
	if p.Stage == types.StageAscendant {
		panic("cultivation: already ascendant; there is no higher stage")
	}
	xpCost, spiritCost, matID, matAmt, chance := rules.StageReq(p.Stage)
	if p.XP < xpCost {
		panic("cultivation: insufficient XP for breakthrough: need " + strconv.FormatInt(xpCost, 10) + ", have " + strconv.FormatInt(p.XP, 10))
	}
	if p.Spirit < spiritCost {
		panic("cultivation: insufficient spirit for breakthrough: need " + strconv.FormatInt(spiritCost, 10) + ", have " + strconv.FormatInt(p.Spirit, 10))
	}
	if matID != "" && players.GetMaterial(me, matID) < matAmt {
		panic("cultivation: insufficient material for breakthrough: need " + strconv.FormatInt(matAmt, 10) + "x " + rules.MaterialName(matID))
	}
	height := runtime.ChainHeight()
	attempts := p.Breakthroughs + p.FailedBreakthroughs
	roll := rules.BreakthroughRoll(height, me, attempts)
	if roll >= chance {
		// UP-11: one player-record write (was SpendSpirit +
		// RecordBreakthrough(false) + GrantXP(insight), three).
		players.ApplyBreakthroughFailure(cross(cur), me, spiritCost)
		return false, "The breakthrough failed; the heavens were unmoved this time (roll " + strconv.Itoa(roll) + " against " + strconv.Itoa(chance) + "). You keep the insight: +" + strconv.FormatInt(rules.BreakthroughInsightXP, 10) + " XP."
	}
	// UP-11: one player-record write for the player state (was SpendXP +
	// SpendSpirit + SetStage + RecordBreakthrough(true), four); the
	// material consumption stays a separate call — it mutates the
	// material inventory, not the player record.
	if matID != "" {
		players.ConsumeMaterial(cross(cur), me, matID, matAmt)
	}
	players.ApplyBreakthroughSuccess(cross(cur), me, xpCost, spiritCost)
	return true, "You ascended to " + (p.Stage + 1).Name() + "!"
}

// Requirements returns the cost of breaking through FROM the given stage to
// the next one: XP, spirit, required material ("" = none) + amount, and the
// success chance in percent.
func Requirements(stage types.Stage) (xp, spirit int64, matID string, matAmt int64, chance int) {
	return rules.StageReq(stage)
}

// LastCultivateHeight returns the height of an address's last Cultivate
// session and whether they have ever cultivated. Read-only, for Render
// pages that show cultivation readiness (UP-09): the world dashboard
// aggregates it, and this realm's own player page derives "ready now" /
// "ready in N blocks (height H)" from it against the current height.
func LastCultivateHeight(addr address) (int64, bool) {
	last, ok := lastCultivate[addr]
	return last, ok
}

// StageName returns the display name of a stage.
func StageName(stage types.Stage) string {
	return stage.Name()
}
