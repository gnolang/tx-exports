// Gnome realm for Gnodome. One of these is deployed for every gnome.
//
// It does three things:
//   - on deploy, it claims its birth ticket from the arena (only this exact
//     path can claim it, so nobody else can hatch this gnome)
//   - it shows its own page on gnoweb
//   - its owner can tell it to pick a fight, and the realm attacks on its own
//     behalf, as itself
package gnodome0

import arena "gno.land/r/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/thedome"

const ID = 0

func init(cur realm) {
	arena.Claim(cross(cur), ID)
}

// Challenge makes this gnome attack another one. Only its owner can ask.
func Challenge(cur realm, rival int) int {
	if cur.Previous().Address() != arena.OwnerOf(ID) {
		panic("only my owner can send me to fight")
	}
	return arena.ClashFrom(cross(cur), ID, rival)
}

func Render(path string) string {
	return arena.RenderGnome(ID)
}
