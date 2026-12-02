// Package artifacts is the RealmCraft living-artifact realm: minting,
// ownership, transfer and equipping of artifacts.
//
// TRUST MODEL (see docs/CONTRACTS.md): user-facing functions authenticate
// the player via cur.Previous() (direct user call only). MintArtifact is
// an interrealm mutator: only the crafting realm may call it, verified by
// exact PkgPath. The crafting realm is trusted to pass the true crafter
// address it authenticated itself, and to pass validated recipe data.
// No realm mutates another realm's state except through these public
// functions.
package artifacts

import (
	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

var (
	artifacts map[int64]types.Artifact
	nextID    int64
	// equipped indexes owner -> category -> equipped artifact ID, so
	// equip, unequip, count and combat-power reads never scan the whole
	// artifact map (UP-03). At most one artifact per category is
	// equipped at a time, so the index holds at most one ID per
	// category per owner. Writers: Equip, Unequip, Transfer
	// (auto-unequips). MintArtifact creates artifacts unequipped.
	// Invariant: a.Equipped == (equipped[a.Owner][a.Category] == a.ID).
	equipped map[address]map[string]int64
	// byOwner indexes owner -> artifact IDs in ascending ID order, so
	// owner reads never scan every artifact minted by everyone
	// (UP-05). Writers: MintArtifact (append — IDs are strictly
	// increasing, so append keeps the slice sorted) and Transfer
	// (ordered removal from the sender, ordered insertion into the
	// recipient). Invariant: byOwner[o] is exactly the sorted set of
	// IDs a with a.Owner == o.
	byOwner map[address][]int64
)

func init() {
	artifacts = make(map[int64]types.Artifact)
	nextID = 1
	equipped = make(map[address]map[string]int64)
	byOwner = make(map[address][]int64)
}

// setEquipped records id as owner's equipped artifact for category.
func setEquipped(owner address, category string, id int64) {
	m := equipped[owner]
	if m == nil {
		m = make(map[string]int64)
		equipped[owner] = m
	}
	m[category] = id
}

// clearEquipped drops owner's equipped entry for category, but only if
// it currently points at id (defensive: never clear another artifact's
// slot).
func clearEquipped(owner address, category string, id int64) {
	if m, ok := equipped[owner]; ok {
		if cur, ok := m[category]; ok && cur == id {
			delete(m, category)
		}
	}
}

// findOwnerPos returns the index of id in owner's sorted ID slice, or
// the position where id would be inserted to keep the slice sorted.
func findOwnerPos(owner address, id int64) int {
	ids := byOwner[owner]
	lo, hi := 0, len(ids)
	for lo < hi {
		mid := (lo + hi) / 2
		if ids[mid] < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// removeFromOwner drops id from owner's sorted ID slice (no-op if absent;
// defensive: the index is only ever written by MintArtifact/Transfer).
func removeFromOwner(owner address, id int64) {
	ids := byOwner[owner]
	pos := findOwnerPos(owner, id)
	if pos < len(ids) && ids[pos] == id {
		byOwner[owner] = append(ids[:pos], ids[pos+1:]...)
	}
}

// insertIntoOwner inserts id into owner's sorted ID slice at its ordered
// position (no-op if already present; defensive).
func insertIntoOwner(owner address, id int64) {
	ids := byOwner[owner]
	pos := findOwnerPos(owner, id)
	if pos < len(ids) && ids[pos] == id {
		return
	}
	ids = append(ids, 0)
	copy(ids[pos+1:], ids[pos:])
	ids[pos] = id
	byOwner[owner] = ids
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("artifacts: direct user call required")
	}
	return prev.Address()
}

// isValidCategory reports whether category is one of the six known
// artifact categories.
func isValidCategory(category string) bool {
	switch category {
	case "Weapon", "Armor", "Ring", "Talisman", "Treasure", "Relic":
		return true
	default:
		return false
	}
}

// mustExist returns the artifact with the given ID, panicking if there is
// none.
func mustExist(id int64) types.Artifact {
	a, ok := artifacts[id]
	if !ok {
		panic("artifacts: artifact not found")
	}
	return a
}

// MintArtifact mints a new artifact. Caller: crafting ONLY. Validates
// rarity (0..4), category (one of the six known), name (charset +
// length per rules.ValidateName — the same rule as character names, so
// no markdown/control characters can enter provenance), recipient
// (non-empty address) and stats (non-negative: a negative stat would be
// a silent debuff minted by a compromised caller). Assigns the next
// sequential ID and the current chain height as CreatedHeight.
// (Audit F-08, Phase 2: name charset, recipient and stats were unchecked.)
func MintArtifact(cur realm, to address, name string, rarity int, category string, power, defense, spiritBonus int64, originRealm string, craftedBy address, history, materialOrigin string) int64 {
	if cur.Previous().PkgPath() != types.RealmCrafting {
		panic("artifacts: only the crafting realm may mint artifacts")
	}
	if rarity < 0 || rarity > 4 {
		panic("artifacts: invalid rarity (must be 0..4)")
	}
	if !isValidCategory(category) {
		panic("artifacts: unknown category: " + category)
	}
	if !rules.ValidateName(name) {
		panic("artifacts: invalid name (2-24 chars, letters/digits/space/_/-)")
	}
	if to == address("") {
		panic("artifacts: cannot mint to an empty address")
	}
	if power < 0 || defense < 0 || spiritBonus < 0 {
		panic("artifacts: artifact stats must be non-negative")
	}
	id := nextID
	nextID++
	artifacts[id] = types.Artifact{
		ID:             id,
		Owner:          to,
		Name:           name,
		Rarity:         rarity,
		Category:       category,
		Power:          power,
		Defense:        defense,
		SpiritBonus:    spiritBonus,
		OriginRealm:    originRealm,
		CraftedBy:      craftedBy,
		CraftHistory:   history,
		MaterialOrigin: materialOrigin,
		CreatedHeight:  runtime.ChainHeight(),
		Equipped:       false,
	}
	// UP-05: IDs are strictly increasing, so appending keeps the
	// owner's slice sorted.
	byOwner[to] = append(byOwner[to], id)
	return id
}

// Transfer moves an artifact to a new owner. User only; the caller must
// own the artifact and the recipient must be a non-empty address
// different from the caller. TRANSFER AUTO-UNEQUIPS: the artifact's
// Equipped flag is cleared atomically with the ownership change, so no
// player can ever be equipped with an artifact they do not own (the new
// owner must Equip it explicitly if they want it equipped).
func Transfer(cur realm, id int64, to address) {
	me := requireUser(cur)
	a := mustExist(id)
	if a.Owner != me {
		panic("artifacts: only the owner can transfer this artifact")
	}
	if to == address("") {
		panic("artifacts: cannot transfer to an empty address")
	}
	if to == me {
		panic("artifacts: cannot transfer to yourself")
	}
	if a.Equipped {
		clearEquipped(me, a.Category, id)
	}
	a.Owner = to
	a.Equipped = false
	artifacts[id] = a
	// UP-05: move the ID between the owners' sorted slices.
	removeFromOwner(me, id)
	insertIntoOwner(to, id)
}

// Equip equips an artifact. User only; the caller must own it. Equipping
// unequips any other equipped artifact of the same category owned by the
// caller, so at most one artifact per category is equipped at a time.
// The equipped index (UP-03) finds that artifact in O(1) instead of
// scanning the whole map.
func Equip(cur realm, id int64) {
	me := requireUser(cur)
	a := mustExist(id)
	if a.Owner != me {
		panic("artifacts: only the owner can equip this artifact")
	}
	if cur, ok := equipped[me][a.Category]; ok && cur != id {
		if o, ok := artifacts[cur]; ok {
			o.Equipped = false
			artifacts[cur] = o
		}
	}
	setEquipped(me, a.Category, id)
	a.Equipped = true
	artifacts[id] = a
}

// Unequip unequips an artifact. User only; the caller must own it.
// Unequipping an already-unequipped artifact is a no-op.
func Unequip(cur realm, id int64) {
	me := requireUser(cur)
	a := mustExist(id)
	if a.Owner != me {
		panic("artifacts: only the owner can unequip this artifact")
	}
	if a.Equipped {
		clearEquipped(me, a.Category, id)
	}
	a.Equipped = false
	artifacts[id] = a
}

// --- reads (plain functions, value copies) ---

// GetArtifact returns a copy of the artifact with the given ID.
func GetArtifact(id int64) (types.Artifact, bool) {
	a, ok := artifacts[id]
	return a, ok
}

// maxPageSize caps any paged list at 50 entries.
const maxPageSize int64 = 50

// validatePage panics on invalid pagination args (offset < 0 or
// limit <= 0) and clamps limit to maxPageSize. It returns the effective
// limit to use.
func validatePage(offset, limit int64) int64 {
	if offset < 0 {
		panic("artifacts: offset must be >= 0")
	}
	if limit <= 0 {
		panic("artifacts: limit must be > 0")
	}
	if limit > maxPageSize {
		limit = maxPageSize
	}
	return limit
}

// pageIDs returns the [offset, offset+limit) window of an already
// ordered ID list plus the total length. An offset beyond the end returns
// an empty slice and the total (not an error).
func pageIDs(all []int64, offset, limit int64) ([]int64, int64) {
	total := int64(len(all))
	if offset >= total {
		return make([]int64, 0), total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	return all[offset:end], total
}

// loadArtifacts returns copies of the artifacts with the given IDs, in
// the order given. Every ID in an owner index is guaranteed to exist.
func loadArtifacts(ids []int64) []types.Artifact {
	out := make([]types.Artifact, 0, len(ids))
	for _, id := range ids {
		if a, ok := artifacts[id]; ok {
			out = append(out, a)
		}
	}
	return out
}

// ListArtifacts returns artifacts in ID order, paginated, plus the total
// number of artifacts ever minted.
//
// Window-first (UP-01): only the requested ID window is fetched —
// artifact IDs are contiguous (1..nextID-1, never deleted), so the
// offset-th artifact is ID offset+1. The old implementation walked
// the whole ID range and copied every record before slicing.
func ListArtifacts(offset, limit int64) ([]types.Artifact, int64) {
	limit = validatePage(offset, limit)
	total := int64(len(artifacts))
	if offset >= total {
		return make([]types.Artifact, 0), total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	out := make([]types.Artifact, 0, end-offset)
	for id := offset + 1; id <= end; id++ {
		if a, ok := artifacts[id]; ok {
			out = append(out, a)
		}
	}
	return out, total
}

// ListByOwnerPaged returns artifacts owned by addr in ID order,
// paginated, plus the total number owned by addr.
//
// Window-first (UP-05): the owner's sorted ID slice is paged before any
// record is loaded, so a page costs O(limit) instead of scanning every
// artifact minted by everyone.
func ListByOwnerPaged(addr address, offset, limit int64) ([]types.Artifact, int64) {
	limit = validatePage(offset, limit)
	ids, total := pageIDs(byOwner[addr], offset, limit)
	return loadArtifacts(ids), total
}

// ListByOwner returns copies of all artifacts owned by addr, in ID order.
//
// Index read (UP-05): loads only the owner's own artifacts instead of
// scanning every artifact minted by everyone.
func ListByOwner(addr address) []types.Artifact {
	return loadArtifacts(byOwner[addr])
}

// CountOwnedCraftedBy returns how many artifacts addr both owns AND
// crafted (i.e. crafted artifacts still owned). It scans only the
// owner's own ID slice (O(U), the same cost class as ListByOwner) without
// loading records: the crafting profile pages the owned list (UP-10), so
// the count cannot come from the page — a page would undercount — and
// loading the full list just to count would defeat the paging.
func CountOwnedCraftedBy(addr address) int {
	n := 0
	for _, id := range byOwner[addr] {
		if a, ok := artifacts[id]; ok && a.CraftedBy == addr {
			n++
		}
	}
	return n
}

// TotalArtifacts returns the number of artifacts ever minted.
func TotalArtifacts() int64 {
	return int64(len(artifacts))
}

// PlayerHasCrafted reports whether addr is recorded as the crafter of any
// artifact (used by the Craftsman's Proof quest).
func PlayerHasCrafted(addr address) bool {
	for _, a := range artifacts {
		if a.CraftedBy == addr {
			return true
		}
	}
	return false
}

// EquippedList returns the artifacts addr currently has equipped, one
// per category, from the equipped index (UP-03) — bounded by the
// category count, never a scan of all artifacts. The order is
// category-map order; callers must not rely on it (GuardianPower only
// sums stats).
func EquippedList(addr address) []types.Artifact {
	out := make([]types.Artifact, 0, len(equipped[addr]))
	for _, id := range equipped[addr] {
		if a, ok := artifacts[id]; ok {
			out = append(out, a)
		}
	}
	return out
}

// CountEquipped returns how many artifacts addr currently has equipped.
// The equipped index holds exactly one entry per equipped artifact
// (at most one per category), so this is the index size (UP-03).
func CountEquipped(addr address) int {
	return len(equipped[addr])
}
