// Package frontier is an example Hexhold plugin. It adds two unit types and
// a building to the season world, all within the world's balance budget.
//
// A plugin is data only: the world checks these stat blocks once, when they
// are registered, and no code of this realm runs while turns resolve.
package frontier

import (
	"strconv"

	"gno.land/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v5"
)

var pikeman, horseArcher, outpost int

func init(cur realm) {
	// A spear type that trades attack for defense: 6 + 16 = 22 = 2 x 11.
	pikeman = world.RegisterUnit(cross(cur), "Pikeman", 0, 6, 16, 11)
	// An archer type that trades defense for attack: 18 + 8 = 26 = 2 x 13.
	horseArcher = world.RegisterUnit(cross(cur), "Horse Archer", 2, 18, 8, 13)
	// A cheap fort with a little income: 30 + 10 x 4 = 70 = its cost.
	outpost = world.RegisterBuilding(cross(cur), "Outpost", 70, 30, 4, false)
}

func Render(_ string) string {
	return "# Frontier, a Hexhold plugin\n\n" +
		"Adds three types to the [season world](/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v5:plugins), " +
		"each exactly on its balance budget:\n\n" +
		"- **Pikeman** (unit " + strconv.Itoa(pikeman) + "), a spear: attack 6, defense 16, cost 11. Holds a line.\n" +
		"- **Horse Archer** (unit " + strconv.Itoa(horseArcher) + "), an archer: attack 18, defense 8, cost 13. Hits hard, breaks easily.\n" +
		"- **Outpost** (building " + strconv.Itoa(outpost) + "): +30% defense and 4 gold an epoch for 70 gold.\n\n" +
		"Join with them through `JoinWith(" + strconv.Itoa(pikeman) + ", 1, " + strconv.Itoa(horseArcher) + ")` " +
		"and build an outpost with the order `B:hex:" + strconv.Itoa(outpost) + "`.\n"
}
