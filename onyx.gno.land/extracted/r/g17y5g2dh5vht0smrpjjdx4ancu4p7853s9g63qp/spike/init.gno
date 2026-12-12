package spike

import "chain/runtime/unsafe"

var operator address

func init() {
	operator = unsafe.OriginCaller()
}
