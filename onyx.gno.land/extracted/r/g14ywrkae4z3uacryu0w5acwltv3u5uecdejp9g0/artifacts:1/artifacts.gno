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
)

func init() {
	artifacts = make(map[int64]types.Artifact)
	nextID = 1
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
	a.Owner = to
	a.Equipped = false
	artifacts[id] = a
}

// Equip equips an artifact. User only; the caller must own it. Equipping
// unequips any other equipped artifact of the same category owned by the
// caller, so at most one artifact per category is equipped at a time.
func Equip(cur realm, id int64) {
	me := requireUser(cur)
	a := mustExist(id)
	if a.Owner != me {
		panic("artifacts: only the owner can equip this artifact")
	}
	for oid, o := range artifacts {
		if oid != id && o.Owner == me && o.Equipped && o.Category == a.Category {
			o.Equipped = false
			artifacts[oid] = o
		}
	}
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

// pageArtifacts returns the [offset, offset+limit) window of an already
// ordered list plus the total length. An offset beyond the end returns an
// empty slice and the total (not an error).
func pageArtifacts(all []types.Artifact, offset, limit int64) ([]types.Artifact, int64) {
	total := int64(len(all))
	if offset >= total {
		return make([]types.Artifact, 0), total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	return all[offset:end], total
}

// ListArtifacts returns artifacts in ID order, paginated, plus the total
// number of artifacts ever minted.
func ListArtifacts(offset, limit int64) ([]types.Artifact, int64) {
	limit = validatePage(offset, limit)
	all := make([]types.Artifact, 0, len(artifacts))
	for id := int64(1); id < nextID; id++ {
		if a, ok := artifacts[id]; ok {
			all = append(all, a)
		}
	}
	return pageArtifacts(all, offset, limit)
}

// ListByOwnerPaged returns artifacts owned by addr in ID order,
// paginated, plus the total number owned by addr.
func ListByOwnerPaged(addr address, offset, limit int64) ([]types.Artifact, int64) {
	limit = validatePage(offset, limit)
	all := make([]types.Artifact, 0)
	for id := int64(1); id < nextID; id++ {
		if a, ok := artifacts[id]; ok && a.Owner == addr {
			all = append(all, a)
		}
	}
	return pageArtifacts(all, offset, limit)
}

// ListByOwner returns copies of all artifacts owned by addr, in ID order.
func ListByOwner(addr address) []types.Artifact {
	out := make([]types.Artifact, 0)
	for id := int64(1); id < nextID; id++ {
		if a, ok := artifacts[id]; ok && a.Owner == addr {
			out = append(out, a)
		}
	}
	return out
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

// CountEquipped returns how many artifacts addr currently has equipped.
func CountEquipped(addr address) int {
	n := 0
	for _, a := range artifacts {
		if a.Owner == addr && a.Equipped {
			n++
		}
	}
	return n
}
