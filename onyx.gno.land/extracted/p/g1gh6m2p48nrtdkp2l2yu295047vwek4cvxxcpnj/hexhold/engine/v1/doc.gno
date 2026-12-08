// Package engine is the Hexhold rules engine: a deterministic territory war
// on a hexagonal map. It keeps no global state, so any realm can import it,
// host its own world and add its own unit and building types.
//
// A World is a ruleset plus one packed byte slice. Everything that changes a
// World is deterministic: the same bytes and the same Turn always give the
// same new bytes, which is what Recompute and Verify rely on.
//
// # Rules
//
// Every player has a Keep and a small territory around it. Each epoch a player
// may give up to MaxOrders orders: recruit units where there is a barracks,
// put up a building, or march units to a neighbouring hex.
//
// All orders of an epoch happen at the same time:
//
//  1. Builds, recruits and departures, player by player. An order that is no
//     longer possible is skipped; the others still run.
//  2. Armies that swap hexes meet in the field and fight on the way.
//  3. Each destination is resolved once, with everyone who arrived there.
//
// There are three classes of unit. Spears beat riders, riders beat archers,
// archers beat spears: a unit gets up to +50% against an enemy made of the
// class it beats. Defenders use their defense value plus the bonus of the
// terrain and building; everyone else uses their attack value. Each side also
// gets a luck factor of 90% to 110% drawn from the turn's seed. The strongest
// side wins the hex and loses as much of its strength as the second side had.
// A tie destroys both and the hex keeps its owner.
//
// Hexes pay gold and score every epoch. Income is settled only when something
// about a player changes, so no call ever loops over all players or hexes to
// pay them. A host can charge upkeep on large realms (see Config), which slows
// a leader down without taking anything away from small players.
//
// A host can also shield newcomers (see Config): for a few epochs nobody can
// march on a new keep, unless its owner attacks another player first.
//
// A player can join at any point of a game while there is a free seat. On a
// crowded map the new keep takes a hex from the largest realm. The only time a
// join is refused for timing is while an epoch is partly resolved.
//
// # Resolving in steps
//
// A Turn can be resolved at once with Resolve, or a few units of work at a time
// with Begin and Step, so a large epoch never has to fit in one transaction.
// Both paths run the same code and give the same result.
package engine
