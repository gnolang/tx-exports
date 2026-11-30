// PKGPATH: gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/z4

// Picking your saved bot as fallback needs a saved bot.
package z4

import (
	rules "gno.land/p/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/brawl"
	"gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/rooms"
)

func main(cur realm) {
	rooms.Create(cross(cur), "Nobody", rules.Hunter, rooms.MyBot, 100, 60)
}

// Error:
// fallback 3 needs a bot saved in mybots
