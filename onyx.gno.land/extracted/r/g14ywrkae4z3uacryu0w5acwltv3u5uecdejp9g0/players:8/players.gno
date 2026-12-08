// Package players is the RealmCraft identity realm: one character per
// address, plus the per-player material inventory and harvest ledger.
//
// TRUST MODEL (see docs/CONTRACTS.md): user-facing functions authenticate
// the player via cur.Previous() (direct user call only). Interrealm
// mutators authenticate the CALLING REALM by exact PkgPath and trust that
// realm to pass the true user address it authenticated itself. No realm
// mutates another realm's state except through these public functions.
package players

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

var (
	players     map[address]types.Player
	materials   map[address]map[string]int64
	lastHarvest map[address]map[string]int64
	total       int64
	// order records addresses in creation order, so ListPlayers can
	// return players deterministically (map iteration order is not).
	order []address
	// names indexes occupied display names by their folded form, so
	// CreateCharacter checks uniqueness in O(1) instead of scanning
	// every player and folding every name (~143k gas per existing
	// player; registration crossed the 20M default gas-wanted at
	// N≈103 — UP-02). The only writer is CreateCharacter, and names
	// are never renamed or freed, so no backfill or sync is needed.
	names map[string]bool
)

func init() {
	players = make(map[address]types.Player)
	materials = make(map[address]map[string]int64)
	lastHarvest = make(map[address]map[string]int64)
	total = 0
	order = make([]address, 0)
	names = make(map[string]bool)
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("players: direct user call required")
	}
	return prev.Address()
}

// requireCaller panics unless the immediate caller realm is exactly path.
func requireCaller(cur realm, path string) {
	if cur.Previous().PkgPath() != path {
		panic("players: unauthorized caller realm: " + cur.Previous().PkgPath())
	}
}

// requireAnyCaller panics unless the immediate caller realm is one of paths.
func requireAnyCaller(cur realm, paths ...string) {
	got := cur.Previous().PkgPath()
	for _, p := range paths {
		if got == p {
			return
		}
	}
	panic("players: unauthorized caller realm: " + got)
}

// mustExist returns the player's record, panicking if there is none.
func mustExist(addr address) types.Player {
	p, ok := players[addr]
	if !ok {
		panic("players: no character for this address; call CreateCharacter first")
	}
	return p
}

// foldName lowercases ASCII A-Z for case-insensitive name comparison.
// Names are ASCII-only (rules.ValidateName), so a byte-wise fold is exact.
func foldName(s string) string {
	b := []byte(s)
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			b[i] = c + ('a' - 'A')
		}
	}
	return string(b)
}

// CreateCharacter registers one character per address.
func CreateCharacter(cur realm, name string) {
	me := requireUser(cur)
	if _, ok := players[me]; ok {
		panic("players: character already exists for this address")
	}
	if !rules.ValidateName(name) {
		panic("players: invalid name (2-24 chars, letters/digits/space/_/-)")
	}
	// Display names must be unique (case-insensitive) so the leaderboard
	// cannot show two indistinguishable entries. (RT-01.) The folded
	// name is looked up in the names index (UP-02) instead of scanning
	// every player.
	if names[foldName(name)] {
		panic("players: name already taken")
	}
	players[me] = types.Player{
		Addr:  me,
		Name:  name,
		Stage: types.StageMortal,
		XP:    0,
		// UP-22: caps come from the stage table, not four hardcoded
		// Mortal values — a stage-table change can no longer leave
		// new characters on stale caps.
		HP:            rules.MaxHPForStage(types.StageMortal),
		MaxHP:         rules.MaxHPForStage(types.StageMortal),
		Spirit:        rules.MaxSpiritForStage(types.StageMortal),
		MaxSpirit:     rules.MaxSpiritForStage(types.StageMortal),
		Reputation:    0,
		SectID:        0,
		CreatedHeight: runtime.ChainHeight(),
	}
	mats := make(map[string]int64)
	for _, m := range rules.StarterMaterials() {
		mats[m.ID] = m.Amt
	}
	materials[me] = mats
	lastHarvest[me] = make(map[string]int64)
	total++
	order = append(order, me)
	names[foldName(name)] = true
}

// --- interrealm mutators (caller-path checked) ---

// GrantXP adds XP. Callers: cultivation, quests.
func GrantXP(cur realm, to address, amt int64) {
	requireAnyCaller(cur, types.RealmCultivation, types.RealmQuests)
	if amt <= 0 {
		panic("players: GrantXP amount must be positive")
	}
	p := mustExist(to)
	p.XP += amt
	players[to] = p
}

// SpendXP removes XP. Callers: cultivation, sects.
func SpendXP(cur realm, from address, amt int64) {
	requireAnyCaller(cur, types.RealmCultivation, types.RealmSects)
	if amt <= 0 {
		panic("players: SpendXP amount must be positive")
	}
	p := mustExist(from)
	if p.XP < amt {
		panic("players: insufficient XP")
	}
	p.XP -= amt
	players[from] = p
}

// GrantSpirit adds spirit, capped at MaxSpirit. Callers: cultivation, quests.
// It returns the spirit actually gained after the cap (UP-17), so callers
// can report the true gain instead of the requested amount — a player at
// full spirit gains 0. Callers that do not need the value may ignore it.
func GrantSpirit(cur realm, to address, amt int64) int64 {
	requireAnyCaller(cur, types.RealmCultivation, types.RealmQuests)
	if amt <= 0 {
		panic("players: GrantSpirit amount must be positive")
	}
	p := mustExist(to)
	gained := amt
	p.Spirit += amt
	if p.Spirit > p.MaxSpirit {
		gained -= p.Spirit - p.MaxSpirit
		p.Spirit = p.MaxSpirit
	}
	// UP-23: no write-back when nothing changed (already at cap).
	if gained != 0 {
		players[to] = p
	}
	return gained
}

// ApplyCultivate applies one Cultivate session's gains in a single
// player-record write: +xp XP and +spirit spirit (capped at MaxSpirit).
// It returns the spirit actually gained after the cap (UP-17). Caller:
// cultivation ONLY. This is the batched form of GrantXP + GrantSpirit
// (UP-11): Cultivate used to perform two mutations plus a full-record
// fetch just to check existence; it now performs one. The granular
// mutators stay available for their other callers (quests still grants
// XP/spirit separately).
func ApplyCultivate(cur realm, to address, xp, spirit int64) int64 {
	requireCaller(cur, types.RealmCultivation)
	if xp <= 0 || spirit <= 0 {
		panic("players: ApplyCultivate amounts must be positive")
	}
	p := mustExist(to)
	gained := spirit
	p.XP += xp
	p.Spirit += spirit
	if p.Spirit > p.MaxSpirit {
		gained -= p.Spirit - p.MaxSpirit
		p.Spirit = p.MaxSpirit
	}
	players[to] = p
	return gained
}

// ApplyBreakthroughFailure applies a failed breakthrough in a single
// player-record write: spends the spirit cost, records the failure, and
// grants the insight XP (rules.BreakthroughInsightXP). Caller:
// cultivation ONLY. This is the batched form of SpendSpirit +
// RecordBreakthrough(false) + GrantXP(insight) (UP-11).
func ApplyBreakthroughFailure(cur realm, from address, spiritCost int64) {
	requireCaller(cur, types.RealmCultivation)
	if spiritCost <= 0 {
		panic("players: ApplyBreakthroughFailure spirit cost must be positive")
	}
	p := mustExist(from)
	if p.Spirit < spiritCost {
		panic("players: insufficient spirit energy")
	}
	p.Spirit -= spiritCost
	p.FailedBreakthroughs++
	p.XP += rules.BreakthroughInsightXP
	players[from] = p
}

// ApplyBreakthroughSuccess applies a successful breakthrough in a single
// player-record write: spends the XP and spirit costs, advances the stage
// (raising the caps and renewing spirit/HP to the new maxima, exactly as
// SetStage does), and records the success. Material consumption, if any,
// stays a separate ConsumeMaterial call — it mutates the material
// inventory, not the player record. Caller: cultivation ONLY. This is
// the batched form of SpendXP + SpendSpirit + SetStage + RecordBreakthrough
// (UP-11). SetStage and RecordBreakthrough remain public (documented in
// docs/CONTRACTS.md) for other callers; cultivation no longer uses them.
func ApplyBreakthroughSuccess(cur realm, from address, xpCost, spiritCost int64) {
	requireCaller(cur, types.RealmCultivation)
	if xpCost <= 0 || spiritCost <= 0 {
		panic("players: ApplyBreakthroughSuccess costs must be positive")
	}
	p := mustExist(from)
	if p.XP < xpCost {
		panic("players: insufficient XP")
	}
	if p.Spirit < spiritCost {
		panic("players: insufficient spirit energy")
	}
	p.XP -= xpCost
	p.Spirit -= spiritCost
	p.Stage++
	p.MaxSpirit = rules.MaxSpiritForStage(p.Stage)
	p.MaxHP = rules.MaxHPForStage(p.Stage)
	p.Spirit = p.MaxSpirit
	p.HP = p.MaxHP
	p.Breakthroughs++
	players[from] = p
}
func SpendSpirit(cur realm, from address, amt int64) {
	requireAnyCaller(cur, types.RealmCultivation, types.RealmTechniques, types.RealmQuests)
	if amt <= 0 {
		panic("players: SpendSpirit amount must be positive")
	}
	p := mustExist(from)
	if p.Spirit < amt {
		panic("players: insufficient spirit energy")
	}
	p.Spirit -= amt
	players[from] = p
}

// SetStage sets the cultivation stage. Caller: cultivation.
// Advancing a stage raises the spirit/HP caps (rules.MaxSpiritForStage /
// MaxHPForStage) and renews the body: spirit and HP are restored to the new
// maxima ("the breakthrough renews the meridians").
func SetStage(cur realm, addr address, stage types.Stage) {
	requireCaller(cur, types.RealmCultivation)
	if stage < types.StageMortal || stage > types.StageAscendant {
		panic("players: invalid stage")
	}
	p := mustExist(addr)
	p.Stage = stage
	p.MaxSpirit = rules.MaxSpiritForStage(stage)
	p.MaxHP = rules.MaxHPForStage(stage)
	p.Spirit = p.MaxSpirit
	p.HP = p.MaxHP
	players[addr] = p
}

// SetSect sets sect membership (0 = none). Caller: sects.
func SetSect(cur realm, addr address, sectID int64) {
	requireCaller(cur, types.RealmSects)
	if sectID < 0 {
		panic("players: invalid sect id")
	}
	p := mustExist(addr)
	p.SectID = sectID
	players[addr] = p
}

// AddReputation adds reputation. Caller: quests ONLY (sects raises its
// own reputation internally via RecordAchievement and never calls this).
// The amount must be positive: quest rewards are all positive, and a
// zero/negative grant would be a no-op or a silent reputation cut with
// no audit trail. (Audit F-05, Phase 2.)
func AddReputation(cur realm, addr address, amt int64) {
	requireCaller(cur, types.RealmQuests)
	if amt <= 0 {
		panic("players: AddReputation amount must be positive")
	}
	p := mustExist(addr)
	p.Reputation += amt
	players[addr] = p
}

// AddMaterial grants materials. Callers: world, quests.
func AddMaterial(cur realm, to address, matID string, amt int64) {
	requireAnyCaller(cur, types.RealmWorld, types.RealmQuests)
	if amt <= 0 {
		panic("players: AddMaterial amount must be positive")
	}
	if !rules.IsMaterial(matID) {
		panic("players: unknown material: " + matID)
	}
	mustExist(to)
	m := materials[to]
	if m == nil {
		m = make(map[string]int64)
		materials[to] = m
	}
	m[matID] += amt
}

// ConsumeMaterial removes one material. Caller: cultivation.
func ConsumeMaterial(cur realm, from address, matID string, amt int64) {
	requireCaller(cur, types.RealmCultivation)
	if amt <= 0 {
		panic("players: ConsumeMaterial amount must be positive")
	}
	mustExist(from)
	// UP-23: one inventory lookup; a nil map reads as 0, same as GetMaterial.
	inv := materials[from]
	if inv[matID] < amt {
		panic("players: insufficient material: " + matID + " (need " + strconv.FormatInt(amt, 10) + ", have " + strconv.FormatInt(inv[matID], 10) + ")")
	}
	inv[matID] -= amt
}

// ConsumeMaterials atomically consumes up to three materials: it checks
// ALL balances first and only then deducts, so a failed craft never
// partially consumes. Caller: crafting. A repeated material ID across
// the three slots is rejected: without this, a recipe listing the same
// material twice would check the balance once and deduct twice, driving
// it negative. (Audit F-06, Phase 2 — latent with current recipes.)
func ConsumeMaterials(cur realm, from address, m1, m2, m3 types.MaterialReq) {
	requireCaller(cur, types.RealmCrafting)
	mustExist(from)
	reqs := [3]types.MaterialReq{m1, m2, m3}
	seen := make(map[string]bool)
	// UP-23: one inventory lookup for all three requirements (6 outer
	// lookups -> 1); a nil map reads as 0, same as GetMaterial.
	inv := materials[from]
	for _, r := range reqs {
		if r.ID == "" {
			continue
		}
		if seen[r.ID] {
			panic("players: ConsumeMaterials duplicate material: " + r.ID)
		}
		seen[r.ID] = true
		if r.Amt <= 0 {
			panic("players: ConsumeMaterials amount must be positive")
		}
		// UP-12: the failure names the material, the required amount,
		// and the amount held — the old preflight in Craft ("missing X
		// xN") is gone, so this message must carry the same detail.
		if inv[r.ID] < r.Amt {
			panic("players: insufficient material: " + r.ID + " (need " + strconv.FormatInt(r.Amt, 10) + ", have " + strconv.FormatInt(inv[r.ID], 10) + ")")
		}
	}
	for _, r := range reqs {
		if r.ID == "" {
			continue
		}
		inv[r.ID] -= r.Amt
	}
}

// RecordHarvest records a harvest at a location. Caller: world.
func RecordHarvest(cur realm, addr address, locID string, height int64) {
	requireCaller(cur, types.RealmWorld)
	mustExist(addr)
	lh := lastHarvest[addr]
	if lh == nil {
		lh = make(map[string]int64)
		lastHarvest[addr] = lh
	}
	lh[locID] = height
}

// RecordBreakthrough records a breakthrough attempt outcome.
// Caller: cultivation.
func RecordBreakthrough(cur realm, addr address, success bool) {
	requireCaller(cur, types.RealmCultivation)
	p := mustExist(addr)
	if success {
		p.Breakthroughs++
	} else {
		p.FailedBreakthroughs++
	}
	players[addr] = p
}

// DamageHP reduces HP by amt, floored at 0 (never negative). Caller:
// quests (Ashen Guardian defeat cost). The quests realm itself caps the
// defeat damage so a player's HP never drops below 1 in a fight.
func DamageHP(cur realm, addr address, amt int64) {
	requireCaller(cur, types.RealmQuests)
	if amt < 0 {
		panic("players: DamageHP amount must not be negative")
	}
	p := mustExist(addr)
	newHP := p.HP - amt
	if newHP < 0 {
		newHP = 0
	}
	// UP-23: no write-back when nothing changed.
	if newHP != p.HP {
		p.HP = newHP
		players[addr] = p
	}
}

// RestoreHP restores HP by amt, capped at MaxHP. Caller: quests (Ashen
// Guardian victory renewal: the guardian's fall renews you).
func RestoreHP(cur realm, addr address, amt int64) {
	requireCaller(cur, types.RealmQuests)
	if amt < 0 {
		panic("players: RestoreHP amount must not be negative")
	}
	p := mustExist(addr)
	newHP := p.HP + amt
	if newHP > p.MaxHP {
		newHP = p.MaxHP
	}
	// UP-23: no write-back when nothing changed (already at MaxHP).
	if newHP != p.HP {
		p.HP = newHP
		players[addr] = p
	}
}

// ConsumeMaterialFor removes one material. Caller: quests (Ashen
// Guardian attempt cost). This is the quests realm's own narrow mutator:
// ConsumeMaterial stays cultivation-only and its allow-list is not
// widened. Sufficient balance or panic.
func ConsumeMaterialFor(cur realm, from address, matID string, amt int64) {
	requireCaller(cur, types.RealmQuests)
	if amt <= 0 {
		panic("players: ConsumeMaterialFor amount must be positive")
	}
	if !rules.IsMaterial(matID) {
		panic("players: unknown material: " + matID)
	}
	mustExist(from)
	// UP-23: one inventory lookup; a nil map reads as 0, same as GetMaterial.
	inv := materials[from]
	if inv[matID] < amt {
		panic("players: insufficient material: " + matID + " (need " + strconv.FormatInt(amt, 10) + ", have " + strconv.FormatInt(inv[matID], 10) + ")")
	}
	inv[matID] -= amt
}

// --- reads ---

// HasPlayer reports whether an address has a character.
func HasPlayer(addr address) bool {
	_, ok := players[addr]
	return ok
}

// LookupPlayer returns a copy of the player's record and whether one
// exists — the non-panicking lookup (UP-22). Callers that need to check
// existence AND fetch the record use this instead of HasPlayer +
// GetPlayer (two lookups, and GetPlayer panics). Callers that only need
// existence still use HasPlayer.
func LookupPlayer(addr address) (types.Player, bool) {
	p, ok := players[addr]
	return p, ok
}

// GetPlayer returns a copy of the player's record.
func GetPlayer(addr address) types.Player {
	return mustExist(addr)
}

// GetMaterial returns how much of a material a player holds.
func GetMaterial(addr address, matID string) int64 {
	if m, ok := materials[addr]; ok {
		return m[matID]
	}
	return 0
}

// GetLastHarvest returns the block height of a player's last harvest at a
// location (0 = never).
func GetLastHarvest(addr address, locID string) int64 {
	if lh, ok := lastHarvest[addr]; ok {
		return lh[locID]
	}
	return 0
}

// TotalPlayers returns the number of registered characters.
func TotalPlayers() int64 {
	return total
}

// validatePage panics on invalid pagination args (offset < 0 or
// limit <= 0) and clamps limit to the shared maxPageSize. It returns the
// effective limit to use. (UP-22: delegates to rules.ValidatePage; the
// panic wording is unchanged.)
func validatePage(offset, limit int64) int64 {
	return rules.ValidatePage(offset, limit, "players")
}

// pagePlayers returns the [offset, offset+limit) window of an already
// ordered list plus the total length. An offset beyond the end returns an
// empty slice and the total (not an error).
func pagePlayers(all []types.Player, offset, limit int64) ([]types.Player, int64) {
	total := int64(len(all))
	start, end := rules.PageWindow(total, offset, limit)
	return all[start:end], total
}

// ListPlayers returns players in creation order (CreatedHeight, then
// address as tiebreak — the order slice records insertion order),
// paginated, plus the total number of registered characters.
//
// Window-first (UP-01): only the requested window is copied — the old
// implementation materialized every player record before slicing, so a
// 10-entry page cost ~94k gas per registered player (~17M gas at N=150
// and past an 80M budget at ~810 players). An offset past the end
// returns an empty page early, so a huge offset never reaches the
// offset+limit sum.
func ListPlayers(offset, limit int64) ([]types.Player, int64) {
	limit = validatePage(offset, limit)
	total := int64(len(order))
	start, end := rules.PageWindow(total, offset, limit)
	out := make([]types.Player, 0, end-start)
	for _, addr := range order[start:end] {
		if p, ok := players[addr]; ok {
			out = append(out, p)
		}
	}
	return out, total
}

// higherRank reports whether a outranks b in the leaderboard order: XP
// descending, then CreatedHeight ascending, then address ascending (so
// the order is fully deterministic even for same-height, same-XP ties).
func higherRank(a, b types.Player) bool {
	if a.XP != b.XP {
		return a.XP > b.XP
	}
	if a.CreatedHeight != b.CreatedHeight {
		return a.CreatedHeight < b.CreatedHeight
	}
	return a.Addr.String() < b.Addr.String()
}

// TopPlayers returns the top players by XP, descending (value copies),
// paginated, plus the total number of registered characters. The
// leaderboard order is XP desc, then CreatedHeight asc, then address asc.
//
// Only the first offset+limit positions are ordered (partial selection
// sort): paging can never return entries past that window, so sorting
// the whole list per page would be O(N^2) work for every read —
// ~100 Sybil characters pushed a full sort past an 80M-gas budget
// (SOL-01). An offset past the end returns an empty page early, so a
// huge offset (e.g. MaxInt64) never reaches the offset+limit sum.
func TopPlayers(offset, limit int64) ([]types.Player, int64) {
	limit = validatePage(offset, limit)
	total := int64(len(players))
	if offset >= total {
		return []types.Player{}, total
	}
	all := make([]types.Player, 0, len(players))
	for _, p := range players {
		all = append(all, p)
	}
	need := offset + limit
	if need > total {
		need = total
	}
	for i := int64(0); i < need; i++ {
		best := i
		for j := i + 1; j < int64(len(all)); j++ {
			if higherRank(all[j], all[best]) {
				best = j
			}
		}
		all[i], all[best] = all[best], all[i]
	}
	return pagePlayers(all, offset, limit)
}
