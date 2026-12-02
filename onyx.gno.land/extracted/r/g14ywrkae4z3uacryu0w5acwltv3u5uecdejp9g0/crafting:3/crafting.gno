// Package crafting is the RealmCraft crafting realm: recipes turn
// materials into living artifacts.
//
// TRUST MODEL (see docs/CONTRACTS.md): Craft authenticates the player
// via cur.Previous() (direct user call only). It consumes materials
// through players.ConsumeMaterials and mints through
// artifacts.MintArtifact, both of which re-verify that the immediate
// caller realm is this crafting realm. Materials are checked in full
// before anything is consumed, so a failed craft consumes nothing.
// No realm mutates another realm's state except through these public
// functions.
package crafting

import (
	"strconv"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

var (
	craftCounts  map[address]int64
	totalCrafted int64
)

func init() {
	craftCounts = make(map[address]int64)
	totalCrafted = 0
}

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("crafting: direct user call required")
	}
	return prev.Address()
}

// BuildCraftHistory builds the provenance history string recorded on a
// crafted artifact: "Forged by <playerName> from <mats> at <origin>",
// where <mats> lists each non-empty recipe material as "<amt>x <id>"
// joined with " + ", and <origin> is the recipe's MaterialOrigin.
// Pure function (no state, no caller checks) so the format is directly
// unit-testable.
//
// The player name is sanitized BEFORE it is embedded (SOL-04): the
// history is echoed verbatim into Render, and sanitizing the whole
// stored string at render time would mangle the legitimate material
// IDs it contains (e.g. iron_ore). Sanitizing only the user-controlled
// part at build time keeps both safe.
func BuildCraftHistory(playerName string, r types.Recipe) string {
	mats := ""
	for _, m := range r.Mats {
		if m.ID == "" {
			continue
		}
		if mats != "" {
			mats += " + "
		}
		mats += strconv.FormatInt(m.Amt, 10) + "x " + m.ID
	}
	return "Forged by " + rules.SanitizeRender(playerName) + " from " + mats + " at " + r.MaterialOrigin
}

// Craft forges the artifact of the given recipe for the caller. User
// only; the caller must have a character and hold every material the
// recipe requires. Materials are consumed atomically (all checked first,
// then deducted by players.ConsumeMaterials) and the artifact is minted
// by the artifacts realm with this realm as its origin. Returns the new
// artifact ID.
func Craft(cur realm, recipeID string) int64 {
	me := requireUser(cur)
	if !players.HasPlayer(me) {
		panic("crafting: no character for this address; call CreateCharacter first")
	}
	r, ok := rules.GetRecipe(recipeID)
	if !ok {
		panic("crafting: unknown recipe: " + recipeID)
	}
	for _, m := range r.Mats {
		if m.ID == "" {
			continue
		}
		if players.GetMaterial(me, m.ID) < m.Amt {
			panic("crafting: missing " + m.ID + " x" + strconv.FormatInt(m.Amt, 10))
		}
	}
	players.ConsumeMaterials(cross(cur), me, r.Mats[0], r.Mats[1], r.Mats[2])
	player := players.GetPlayer(me)
	history := BuildCraftHistory(player.Name, r)
	id := artifacts.MintArtifact(cross(cur), me, r.ResultName, r.ResultRarity, r.ResultCategory, r.ResultPower, r.ResultDefense, r.ResultSpirit, types.RealmCrafting, me, history, r.MaterialOrigin)
	craftCounts[me]++
	totalCrafted++
	return id
}

// --- reads (plain functions, value copies) ---

// GetRecipe returns one recipe by ID.
func GetRecipe(id string) (types.Recipe, bool) {
	return rules.GetRecipe(id)
}

// ListRecipes returns all recipes.
func ListRecipes() []types.Recipe {
	return rules.Recipes()
}

// CraftCount returns how many artifacts addr has crafted.
func CraftCount(addr address) int64 {
	return craftCounts[addr]
}

// TotalCrafted returns the total number of artifacts crafted by anyone.
func TotalCrafted() int64 {
	return totalCrafted
}
