// Package timeprobe records what time.Now() returns inside a transaction.
package timeprobe

import (
	"chain/runtime"
	"strconv"
	"time"
)

var last string

// Tick stores the current block height, Unix seconds and nanoseconds.
func Tick(cur realm) string {
	n := time.Now()
	last = "height=" + strconv.FormatInt(runtime.ChainHeight(), 10) + " sec=" + strconv.FormatInt(n.Unix(), 10) +
		" nanos=" + strconv.Itoa(n.Nanosecond()) + " unixnano=" + strconv.FormatInt(n.UnixNano(), 10)
	return last
}

func Render(string) string { return last }
