// PKGPATH: gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/z2

// Bad names and profiles are refused.
package z2

import "gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/mybots/v3"

func main(cur realm) {
	println(mybots.Check("Fox", "c1t3i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check("", "c1t3i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check(" Fox", "c1t3i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check("A/B", "c1t3i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check("Seventeen letters", "c1t3i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check("Fox", "c1t2i1f6j8r6a7b2s5d4k0"))
	println(mybots.Check("Fox", "c1t3i1f6j8r6a7b2s5d4k"))
	println(mybots.Check("Fox", "t3c1i1f6j8r6a7b2s5d4k0"))
	println(mybots.Count())
}

// Output:
// ok
// name is 1 to 16 characters, no space at either end
// name is 1 to 16 characters, no space at either end
// name uses letters, digits, spaces, - and ' only
// name is 1 to 16 characters, no space at either end
// profile: t is 3 to 9
// profile: 11 letter-digit pairs, like c1t3i1f6j8r6a7b2s5d4k0
// profile: expected c at 1
// 0
