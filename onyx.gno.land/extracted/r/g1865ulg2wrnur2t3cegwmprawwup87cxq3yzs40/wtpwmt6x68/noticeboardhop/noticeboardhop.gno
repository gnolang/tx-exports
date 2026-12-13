// Package noticeboardhop is a Who Goes There probe: a stranger's pass-through realm.
package noticeboardhop

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x68/noticeboard"

func Post(cur realm) {
	target.Post(cross(cur), "wgt")
}

func SetNotice(cur realm) {
	target.SetNotice("wgt")
}

func Render(_ string) string { return "# noticeboardhop\n\nWho Goes There probe (hop) for a sandbox clone.\n" }
