package hello

import (
	"chain"
	"chain/runtime"
	"strconv"
)

var count int64

func Increment(cur realm) {
	count++
	chain.Emit("increment", "caller", string(cur.Previous().Address()), "count", strconv.FormatInt(count, 10))
}

func Count() int64 { return count }

func Height() int64 { return runtime.ChainHeight() }

func Render(path string) string {
	return "# Imara live spike\n\nCounter: " + strconv.FormatInt(count, 10) + "\nHeight: " + strconv.FormatInt(Height(), 10)
}
