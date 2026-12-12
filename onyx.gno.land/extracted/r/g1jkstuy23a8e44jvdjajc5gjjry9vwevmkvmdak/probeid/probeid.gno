package probeid

import "chain/runtime/unsafe"

var origin, prevAddr, prevPath, curAddr, curPath string

func init() {
	origin = unsafe.OriginCaller().String()
	p := unsafe.PreviousRealm()
	prevAddr = p.Address().String()
	prevPath = p.PkgPath()
	c := unsafe.CurrentRealm()
	curAddr = c.Address().String()
	curPath = c.PkgPath()
}

func Render(_ string) string {
	return "origin=[" + origin + "] prevAddr=[" + prevAddr + "] prevPath=[" + prevPath + "] curAddr=[" + curAddr + "] curPath=[" + curPath + "]"
}
