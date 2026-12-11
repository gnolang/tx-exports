package probe

import "chain/runtime/unsafe"

// Sent reports the coins sent with the call.
func Sent() string { return unsafe.OriginSend().String() }
