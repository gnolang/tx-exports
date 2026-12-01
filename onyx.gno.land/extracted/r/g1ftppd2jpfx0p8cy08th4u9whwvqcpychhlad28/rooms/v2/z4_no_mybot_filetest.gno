// PKGPATH: gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/z4

// Picking your saved bot as fallback needs a saved bot.
package z4

import (
	rules "gno.land/p/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/brawl/v2"
	"gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/rooms/v2"
)

func main(cur realm) {
	rooms.Create(cross(cur), "Nobody", rules.Hunter, rooms.MyBot, 5, 60, 30)
}

// Error:
// fallback 3 needs a bot saved in mybots
