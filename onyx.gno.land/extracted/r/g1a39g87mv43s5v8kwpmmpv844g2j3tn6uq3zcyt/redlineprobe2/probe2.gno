package redlineprobe2

import (
	"gno.land/p/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redlineprobe/diff"
	"gno.land/p/nt/avl/v0"
)

var notes avl.Tree

func init() {
	notes.Set("a", "line one\nline two\nline three")
	notes.Set("b", "line one\nline 2\nline three")
}

func Render(_ string) string {
	a, _ := notes.Get("a")
	b, _ := notes.Get("b")
	e := diff.Myers(diff.SplitLines(a.(string)), diff.SplitLines(b.(string)))
	return "# redline probe 2\n\nDependency probe (p/ diff + p/nt/avl).\n\n```diff\n" + diff.Unified(diff.Hunks(e, 1)) + "\n```\n"
}