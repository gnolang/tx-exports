// Package taproomhop is a Who Goes There probe: a stranger's pass-through realm.
package taproomhop

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x100/taproom"

func SetBarkeep(cur realm) {
	target.SetBarkeep(cross(cur), address("g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys"))
}

func SetPrice(cur realm) {
	target.SetPrice(cross(cur), 1)
}

func Render(_ string) string { return "# taproomhop\n\nWho Goes There probe (hop) for a sandbox clone.\n" }
