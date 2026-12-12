// Package wgtpingb is a deploy probe (Previous, IsUserCall, PkgPath).
package wgtpingb

func Prev(_ int, rlm realm) string {
	p := rlm.Previous()
	if p.IsUserCall() {
		return p.PkgPath()
	}
	return p.Address().String()
}
