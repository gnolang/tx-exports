// Package tabtokenlure is a Who Goes There probe: a hostile realm an owner is lured into signing.
package tabtokenlure

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x3/tabtoken"

func Mint(cur realm) {
	target.Mint(cross(cur), address("g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys"), 1)
}

func SetAdmin(cur realm) {
	target.SetAdmin(cross(cur), address("g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys"))
}

func Transfer(cur realm) {
	target.Transfer(cross(cur), address("g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys"), 1)
}

func Render(_ string) string { return "# tabtokenlure\n\nWho Goes There probe (lure) for a sandbox clone.\n" }
