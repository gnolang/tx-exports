package quizone_probe

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
)

var count int64

func Ping(cur realm, msg string) {
	if !cur.Previous().IsUserCall() {
		panic("user only")
	}
	_ = unsafe.OriginSend()
	count++
	chain.Emit("Ping", "msg", msg, "count", strconv.FormatInt(count, 10))
}

func Render(path string) string {
	return "count=" + strconv.FormatInt(count, 10)
}
