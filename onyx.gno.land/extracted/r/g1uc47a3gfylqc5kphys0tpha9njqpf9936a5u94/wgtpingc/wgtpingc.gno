// Package wgtpingc is a deploy probe: a realm-local guard helper that takes the realm value.
package wgtpingc

var admin = address("g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94")
var n int

func mustBeCaller(want address, rlm realm) {
	if !rlm.IsCurrent() {
		panic("stale")
	}
	if rlm.Previous().Address() != want {
		panic("not the caller")
	}
}

func Bump(cur realm) {
	mustBeCaller(admin, cur)
	n++
}

func Render(_ string) string { return "probe" }
