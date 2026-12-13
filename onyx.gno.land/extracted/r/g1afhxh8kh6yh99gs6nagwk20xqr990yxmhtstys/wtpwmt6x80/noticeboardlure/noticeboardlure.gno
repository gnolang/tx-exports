// Package noticeboardlure is a Who Goes There probe: a hostile realm an owner is lured into signing.
package noticeboardlure

import target "gno.land/r/g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug/wtpwmt6x80/noticeboard"

func Post(cur realm) {
	target.Post(cross(cur), "wgt")
}

func SetNotice(cur realm) {
	target.SetNotice("wgt")
}

func Render(_ string) string { return "# noticeboardlure\n\nWho Goes There probe (lure) for a sandbox clone.\n" }
