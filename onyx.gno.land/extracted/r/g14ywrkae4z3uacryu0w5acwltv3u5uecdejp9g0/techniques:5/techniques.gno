// Package techniques is the RealmCraft technique library: learn techniques
// (or level them up) for spirit, and receive sect-bound techniques bestowed
// by a sect.
//
// SECT-TECHNIQUE REGISTRY (per-sect binding): this realm owns the single
// mapping of sect-bound techniques to sects,
// sectTechniques map[int64]map[string]bool (sect ID -> set of technique
// IDs registered to that sect). A sect-bound technique (OriginRealm ==
// RealmSects) may be granted to, or learned by, a player only through a
// sect where it is registered. The static table in rules.Techniques()
// carries SectID 0 for every technique; binding lives ONLY in this
// registry, so any sect — not just the first one created — can own sect
// techniques. There is no reverse map: one map is the single source of
// truth.
//
// TRUST MODEL (see docs/CONTRACTS.md): LearnTechnique authenticates the
// player via cur.Previous() (direct user call only). GrantTechnique,
// RegisterSectTechnique and RevokeSectTechnique are interrealm mutators:
// they verify the immediate caller realm is exactly the sects realm and
// trust that realm to have verified sect existence and leader authority
// before calling (same trust model as GrantTechnique — this realm
// deliberately does NOT import sects, since sects imports techniques and
// the reverse import would be a cycle). All spirit is spent through the
// players realm. Sect membership itself is read from the player's record.
//
// LEAVE-SECT RULE: already-learned sect techniques are KEPT (knowledge
// cannot be unlearned), but the player cannot learn/level them further
// and cannot receive new grants for them until they join a sect where the
// technique is registered. This falls out of the LearnTechnique registry
// check below — there is no extra revocation code.
//
// LEGACY FIELD: types.Technique.SectID is kept for backward compatibility
// but is UNUSED for binding (always 0 in the static table). Do not read it
// to decide sect access; read the registry instead.
package techniques

import (
	"strconv"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

var (
	learned map[address]map[string]int
	// sectTechniques is the per-sect registry: sect ID -> set of
	// sect-bound technique IDs registered to that sect. Single owner of
	// the sect<->technique mapping; see the package header.
	sectTechniques map[int64]map[string]bool
)

func init() {
	learned = make(map[address]map[string]int)
	sectTechniques = make(map[int64]map[string]bool)
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("techniques: direct user call required")
	}
	return prev.Address()
}

// mustHaveCharacter returns the caller's player record, panicking if they
// have no character yet. (UP-22: one LookupPlayer call instead of
// HasPlayer + GetPlayer.)
func mustHaveCharacter(me address) types.Player {
	p, ok := players.LookupPlayer(me)
	if !ok {
		panic("techniques: no character for this address; call CreateCharacter first")
	}
	return p
}

// levelOf returns the level an address has learned a technique at (0 = not
// learned).
func levelOf(addr address, techID string) int {
	if m, ok := learned[addr]; ok {
		return m[techID]
	}
	return 0
}

// isRegistered reports whether a technique is registered to a sect in the
// per-sect registry (sectID 0 is never registered).
func isRegistered(sectID int64, techID string) bool {
	if sectID <= 0 {
		return false
	}
	return sectTechniques[sectID][techID]
}

// LearnTechnique learns a technique, or levels it up if already learned
// (the energy cost applies again on every level-up). Checks, in order:
// the technique exists, it is not already at max level, the player meets
// the stage requirement, the prereq technique is learned, the player meets
// the sect restriction, and the player can pay the energy cost in spirit.
//
// Sect restriction: for a sect-bound technique (OriginRealm == RealmSects)
// the player must belong to a sect where the technique is registered
// (registry lookup on the player's current SectID; SectID 0 is rejected).
// Open techniques (OriginRealm == "") are unaffected. A player who LEAVES
// a sect keeps already-learned levels but can no longer learn/level the
// technique until they join a sect where it is registered.
func LearnTechnique(cur realm, techID string) {
	me := requireUser(cur)
	p := mustHaveCharacter(me)
	tech, ok := rules.GetTechnique(techID)
	if !ok {
		panic("techniques: unknown technique: " + techID)
	}
	// UP-23: fetch the player's learned map once and reuse it for the
	// level, prereq, and mutation reads below (a nil map reads as 0).
	m := learned[me]
	lvl := m[techID]
	if lvl >= tech.MaxLevel {
		panic("techniques: " + tech.Name + " is already at max level " + strconv.Itoa(tech.MaxLevel))
	}
	if p.Stage < tech.MinStage {
		panic("techniques: " + tech.Name + " requires stage " + tech.MinStage.Name() + " (you are " + p.Stage.Name() + ")")
	}
	if tech.Prereq != "" && m[tech.Prereq] < 1 {
		pre, _ := rules.GetTechnique(tech.Prereq)
		panic("techniques: " + tech.Name + " requires first learning " + pre.Name)
	}
	if tech.OriginRealm == types.RealmSects && !isRegistered(p.SectID, techID) {
		panic("techniques: " + tech.Name + " is bound to sects that have registered it; you are not in a sect where it is registered")
	}
	players.SpendSpirit(cross(cur), me, tech.EnergyCost)
	if m == nil {
		m = make(map[string]int)
		learned[me] = m
	}
	// UP-23: the learned map was already fetched above for the level
	// and prereq checks — reuse it instead of fetching it again.
	m[techID] = lvl + 1
}

// RegisterSectTechnique registers a sect-bound technique to a sect, so
// that sect may grant it and its members may learn it. Only the sects
// realm may call it: the caller is verified by exact PkgPath, and this
// realm trusts the sects realm to have verified that the sect exists and
// that the caller is its leader before calling (same trust model as
// GrantTechnique; this realm cannot check sect existence itself without
// importing sects, which would be a cycle). Registering an
// already-registered pair is an idempotent no-op success.
func RegisterSectTechnique(cur realm, sectID int64, techID string) {
	if cur.Previous().PkgPath() != types.RealmSects {
		panic("techniques: unauthorized caller realm: " + cur.Previous().PkgPath())
	}
	if sectID <= 0 {
		panic("techniques: invalid sect ID")
	}
	tech, ok := rules.GetTechnique(techID)
	if !ok {
		panic("techniques: unknown technique: " + techID)
	}
	if tech.OriginRealm != types.RealmSects {
		panic("techniques: " + tech.Name + " is not a sect technique")
	}
	set := sectTechniques[sectID]
	if set == nil {
		set = make(map[string]bool)
		sectTechniques[sectID] = set
	}
	set[techID] = true
}

// RevokeSectTechnique removes a technique's registration from a sect, so
// that sect may no longer grant it and its members may no longer learn or
// level it (already-learned levels are kept). Only the sects realm may
// call it (same trust model as RegisterSectTechnique). Revoking a pair
// that is not registered is a safe no-op.
func RevokeSectTechnique(cur realm, sectID int64, techID string) {
	if cur.Previous().PkgPath() != types.RealmSects {
		panic("techniques: unauthorized caller realm: " + cur.Previous().PkgPath())
	}
	if set, ok := sectTechniques[sectID]; ok {
		delete(set, techID)
	}
}

// GrantTechnique bestows a sect-bound technique on a sect member at level 1
// (or levels it up if already learned), free of energy cost. Only the sects
// realm may call it; it re-verifies the sect binding itself by checking the
// per-sect registry: the technique must be registered to the passed sect.
func GrantTechnique(cur realm, to address, techID string, sectID int64) {
	if cur.Previous().PkgPath() != types.RealmSects {
		panic("techniques: unauthorized caller realm: " + cur.Previous().PkgPath())
	}
	tech, ok := rules.GetTechnique(techID)
	if !ok {
		panic("techniques: unknown technique: " + techID)
	}
	if tech.OriginRealm != types.RealmSects {
		panic("techniques: " + tech.Name + " is not a sect technique")
	}
	if !isRegistered(sectID, techID) {
		panic("techniques: " + tech.Name + " is not registered to sect #" + strconv.FormatInt(sectID, 10))
	}
	if !players.HasPlayer(to) {
		panic("techniques: no character for this address; call CreateCharacter first")
	}
	// UP-23: fetch the learned map once and reuse it for the level
	// check and the mutation (a nil map reads as 0).
	m := learned[to]
	lvl := m[techID]
	if lvl >= tech.MaxLevel {
		panic("techniques: " + tech.Name + " is already at max level " + strconv.Itoa(tech.MaxLevel))
	}
	if m == nil {
		m = make(map[string]int)
		learned[to] = m
	}
	m[techID] = lvl + 1
}

// --- reads ---

// GetTechnique returns one technique by ID.
func GetTechnique(id string) (types.Technique, bool) {
	return rules.GetTechnique(id)
}

// ListTechniques returns the whole technique library.
func ListTechniques() []types.Technique {
	return rules.Techniques()
}

// IsRegistered reports whether a sect-bound technique is registered to a
// sect in the per-sect registry.
func IsRegistered(sectID int64, techID string) bool {
	return isRegistered(sectID, techID)
}

// GetLevel returns the level an address has learned a technique at
// (0 = not learned).
func GetLevel(addr address, techID string) int {
	return levelOf(addr, techID)
}

// LearnedCount returns how many techniques an address has learned, from
// the learned map directly (UP-13: O(1) — the dashboard used to copy the
// whole learned map just to count it).
func LearnedCount(addr address) int {
	return len(learned[addr])
}

// TotalLevels returns the sum of the levels an address has learned across
// all techniques, summing the learned map directly instead of copying it
// first (UP-23: GuardianPower used to copy the map via LearnedList just
// to sum it).
func TotalLevels(addr address) int {
	total := 0
	for _, lvl := range learned[addr] {
		total += lvl
	}
	return total
}

// LearnedList returns a COPY of the techniques an address has learned
// (technique ID -> level).
func LearnedList(addr address) map[string]int {
	out := make(map[string]int)
	for id, lvl := range learned[addr] {
		out[id] = lvl
	}
	return out
}
