package tavern_smoke

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

var count int64

func Increment(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("attached coins are not accepted")
	}
	count++
	return count
}

func Render(path string) string {
	return ufmt.Sprintf("# Tavern Smoke\n\nCounter: %d\n", count)
}
