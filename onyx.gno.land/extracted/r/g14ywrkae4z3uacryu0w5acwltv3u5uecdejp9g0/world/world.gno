// Package world is the RealmCraft world realm: the starting world, its
// locations, and the harvest action. It is also the Render aggregator:
// its Render routes read the other realms' READ functions only and never
// mutate state.
//
// TRUST MODEL (see docs/CONTRACTS.md): Harvest authenticates the player
// via cur.Previous() (direct user call only) and trusts the players realm
// to enforce its own caller checks on AddMaterial/RecordHarvest — this
// realm calls them as cross(cur), so players sees PkgPath
// "gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/world". No realm mutates another realm's state
// except through these public functions. Harvest failures are panics
// (clear messages); a panic aborts the whole tx, so no partial harvest
// can ever land.
package world

import (
	"strconv"

	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

// requireUser returns the calling user address, panicking unless this is a
// direct user call (MsgCall from an EOA).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("world: direct user call required")
	}
	return prev.Address()
}

// Harvest gathers a location's material. The caller must have a character,
// the location must exist, the character's stage must meet the location's
// minimum stage, and the harvest cooldown (rules.HarvestCooldownBlocks)
// must have passed since the caller's last harvest at this location. The
// first harvest at a location is always allowed (last harvest height 0).
func Harvest(cur realm, locID string) string {
	me := requireUser(cur)
	if !players.HasPlayer(me) {
		panic("world: no character for this address; call CreateCharacter first")
	}
	loc, ok := rules.GetLocation(locID)
	if !ok {
		panic("world: unknown location: " + locID)
	}
	p := players.GetPlayer(me)
	if p.Stage < loc.MinStage {
		panic("world: stage too low to harvest here; requires " + loc.MinStage.Name())
	}
	now := runtime.ChainHeight()
	last := players.GetLastHarvest(me, locID)
	if last != 0 && now-last < rules.HarvestCooldownBlocks {
		panic("world: the land needs time to recover; harvest again in " +
			strconv.FormatInt(rules.HarvestCooldownBlocks-(now-last), 10) + " blocks")
	}
	players.AddMaterial(cross(cur), me, loc.MaterialID, loc.MaterialAmt)
	players.RecordHarvest(cross(cur), me, locID, now)
	return "You harvest " + strconv.FormatInt(loc.MaterialAmt, 10) + "x " +
		rules.MaterialName(loc.MaterialID) + " at " + loc.Name + "."
}

// GetLocation returns one location by ID (value copy).
func GetLocation(id string) (types.Location, bool) {
	return rules.GetLocation(id)
}

// ListLocations returns all starting-world locations (value copies).
func ListLocations() []types.Location {
	return rules.Locations()
}
