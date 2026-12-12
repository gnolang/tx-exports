package avlt

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

type Item struct{ N int }

var (
	byValue avl.Tree
	byPtr   = avl.NewTree()
	count   int
)

func AddValue(cur realm) int {
	count++
	byValue.Set(strconv.Itoa(count), &Item{N: count})
	return byValue.Size()
}

func AddPtr(cur realm) int {
	count++
	byPtr.Set(strconv.Itoa(count), &Item{N: count})
	return byPtr.Size()
}
