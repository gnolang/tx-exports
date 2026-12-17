package loreweave

import lw "gno.land/p/nym-loreweave001/loreweave"

// Public read-only interrealm API.
// Every getter returns safe value copies (never raw internal pointers)
// so external realms can read Canon lore without mutating Loreweave state.

// GetWorld returns a value copy of a World by ID.
func GetWorld(worldID string) (lw.World, bool) {
	return graph.GetWorld(worldID)
}

// ListWorlds returns value copies of all Worlds in deterministic ID order.
func ListWorlds() []lw.World {
	return graph.ListWorlds()
}

// GetEntity returns a deep-cloned value copy of an Entity by ID.
func GetEntity(entityID string) (lw.Entity, bool) {
	return graph.GetEntity(entityID)
}

// GetRelation returns a value copy of a Relation by ID.
func GetRelation(relID string) (lw.Relation, bool) {
	return graph.GetRelation(relID)
}

// GetRelations returns all outgoing and incoming relations connected to entityID.
func GetRelations(entityID string) []lw.Relation {
	return graph.GetRelations(entityID)
}

// GetOutgoingRelations returns all relations originating from entityID.
func GetOutgoingRelations(entityID string) []lw.Relation {
	return graph.GetOutgoingRelations(entityID)
}

// GetIncomingRelations returns all relations pointing to entityID.
func GetIncomingRelations(entityID string) []lw.Relation {
	return graph.GetIncomingRelations(entityID)
}

// IsCanon returns true if entityID exists and has been locked as immutable Canon.
func IsCanon(entityID string) bool {
	return graph.IsCanon(entityID)
}

// IsRelationCanon returns true if relID exists and has been locked as immutable Canon.
func IsRelationCanon(relID string) bool {
	return graph.IsRelationCanon(relID)
}

// GetContributorStats returns a value copy of an address's Proof-of-Lore metrics.
func GetContributorStats(addr address) (lw.ContributorStats, bool) {
	return graph.GetContributorStats(addr)
}

// GetLeaderboard returns top contributors sorted deterministically by LoreScore descending.
func GetLeaderboard(limit int) []lw.ContributorStats {
	return graph.GetLeaderboard(limit)
}

// WorldCount returns the total number of Worlds.
func WorldCount() int {
	return graph.WorldCount()
}

// EntityCount returns the total number of Entities.
func EntityCount() int {
	return graph.EntityCount()
}

// RelationCount returns the total number of Relations.
func RelationCount() int {
	return graph.RelationCount()
}
