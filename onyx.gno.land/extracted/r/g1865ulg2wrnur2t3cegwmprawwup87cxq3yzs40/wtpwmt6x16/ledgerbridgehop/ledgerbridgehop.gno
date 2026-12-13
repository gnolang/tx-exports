// Package ledgerbridgehop is a Who Goes There probe: a stranger's pass-through realm.
package ledgerbridgehop

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x16/ledgerbridge"

func SetFee(cur realm) {
	target.SetFee(cross(cur), 1)
}

func Render(_ string) string { return "# ledgerbridgehop\n\nWho Goes There probe (hop) for a sandbox clone.\n" }
