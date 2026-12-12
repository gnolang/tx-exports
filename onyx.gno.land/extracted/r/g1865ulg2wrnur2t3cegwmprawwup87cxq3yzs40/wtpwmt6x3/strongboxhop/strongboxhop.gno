// Package strongboxhop is a Who Goes There probe: a stranger's pass-through realm.
package strongboxhop

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x3/strongbox"

func SetKeeper(cur realm) {
	target.SetKeeper(cross(cur), address("g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys"))
}

func SetMotto(cur realm) {
	target.SetMotto(cross(cur), "wgt")
}

func Withdraw(cur realm) {
	target.Withdraw(cross(cur), 1)
}

func Render(_ string) string { return "# strongboxhop\n\nWho Goes There probe (hop) for a sandbox clone.\n" }
