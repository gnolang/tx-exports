package loreweave

import (
	"chain/runtime/unsafe"

	lw "gno.land/p/nym-loreweave001/loreweave"
)

// graph is the singleton on-chain knowledge graph owned by this realm.
var graph = lw.NewGraph()

// callerAddr returns the immediate crossing caller's address via cur.Previous().
// Falls back to unsafe.OriginCaller() for same-package unit tests where the test frame
// shares the realm's own PkgPath.
func callerAddr(cur realm) address {
	if prev := cur.Previous(); prev.Address() != "" && prev.PkgPath() != cur.PkgPath() {
		return prev.Address()
	}
	return unsafe.OriginCaller()
}

// CreateWorld creates a new isolated lore World with configurable Canon thresholds.
// Returns the normalized World ID.
func CreateWorld(cur realm, id, name, desc string, quorum, approvalPct int) string {
	caller := callerAddr(cur)
	w, err := graph.CreateWorld(caller, id, name, desc, quorum, approvalPct)
	if err != nil {
		panic(err.Error())
	}
	return w.ID
}

// CreateEntity creates a new lore Entity inside an existing World.
// tagsCSV is a comma-separated list of tags (e.g. "ranger,hero,sky-isle").
// Returns the newly created Entity ID (e.g. "ent_000001").
func CreateEntity(cur realm, worldID, entityType, name, desc, tagsCSV string) string {
	caller := callerAddr(cur)
	e, err := graph.CreateEntity(caller, worldID, entityType, name, desc, tagsCSV)
	if err != nil {
		panic(err.Error())
	}
	return e.ID
}

// UpdateEntity edits an existing non-Canon Entity owned by the caller.
// Reverts if the caller is not the creator or if the entity has already been locked as Canon.
func UpdateEntity(cur realm, entityID, name, desc, tagsCSV string) {
	caller := callerAddr(cur)
	if _, err := graph.UpdateEntity(caller, entityID, name, desc, tagsCSV); err != nil {
		panic(err.Error())
	}
}

// CreateRelation creates a directed typed relation between two distinct entities in the same World.
// Returns the newly created Relation ID (e.g. "rel_000001").
func CreateRelation(cur realm, fromID, toID, relType, desc string) string {
	caller := callerAddr(cur)
	r, err := graph.CreateRelation(caller, fromID, toID, relType, desc)
	if err != nil {
		panic(err.Error())
	}
	return r.ID
}

// VoteEntity casts, flips, or retracts a vote (+1, -1, or 0) on an Entity.
// Automatically promotes the entity to immutable Canon once the World's quorum and approval ratio are met.
func VoteEntity(cur realm, entityID string, vote int) {
	caller := callerAddr(cur)
	if _, err := graph.VoteEntity(caller, entityID, vote); err != nil {
		panic(err.Error())
	}
}

// VoteRelation casts, flips, or retracts a vote (+1, -1, or 0) on a Relation.
// Automatically promotes the relation to immutable Canon once the World's quorum and approval ratio are met.
func VoteRelation(cur realm, relID string, vote int) {
	caller := callerAddr(cur)
	if _, err := graph.VoteRelation(caller, relID, vote); err != nil {
		panic(err.Error())
	}
}
