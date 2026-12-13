// Package ledgerbridgelure is a Who Goes There probe: a hostile realm an owner is lured into signing.
package ledgerbridgelure

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x16/ledgerbridge"

func SetFee(cur realm) {
	target.SetFee(cross(cur), 1)
}

func Render(_ string) string { return "# ledgerbridgelure\n\nWho Goes There probe (lure) for a sandbox clone.\n" }
