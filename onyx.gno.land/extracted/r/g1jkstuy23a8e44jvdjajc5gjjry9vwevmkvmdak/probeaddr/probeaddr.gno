package probeaddr

import "chain/runtime/unsafe"

var (
	a address
	s string
)

func init() {
	a = unsafe.OriginCaller()
	s = a.String()
}

func Render(_ string) string {
	return "a=[" + a.String() + "] s=[" + s + "]"
}
