package f3

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

type good struct{ t *avl.Tree }

func newGood() *good { return &good{t: avl.NewTree()} }

func (v *good) Set(k string, x int) { v.t.Set(k, x) }
func (v *good) Size() int           { return v.t.Size() }
func (v *good) Get(k string) (int, bool) {
	x := v.t.Get(k)
	if x == nil {
		return 0, false
	}
	return x.(int), true
}
func (v *good) Keys(offset, limit int) []string {
	var out []string
	v.t.IterateByOffset(offset, limit, func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// backwards returns the keys in reverse order.
type backwards struct{ *good }

func (v backwards) Keys(offset, limit int) []string {
	ks := v.good.Keys(0, v.Size())
	for i, j := 0, len(ks)-1; i < j; i, j = i+1, j-1 {
		ks[i], ks[j] = ks[j], ks[i]
	}
	return ks
}

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", newGood()))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", backwards{newGood()}), "Keys(0,"))
	used := newGood()
	used.Set("old", 1)
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", used), "the vault must be empty"))
}
