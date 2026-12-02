// PKGPATH: gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/z4

// One publish on its own, to keep an eye on gas and storage per move.
package z4

import "gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/moves/v3"

func main(cur realm) {
	println(moves.Publish(cross(cur), "Blink Thief/84/D82S11"))
}

// Output:
// 1
