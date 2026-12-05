package workrules

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/testkit/v3"
	"testing"
)

func TestRepositoryBoundaries(cur realm, t *testing.T) {
	for _, s := range []string{"owner/repo", "owner/a-b.c_2"} {
		testkit.True(t, Repository(s))
	}
	for _, s := range []string{"owner/..", "../repo", "https://github.com/a/b", "a/b/c", "a/"} {
		testkit.False(t, Repository(s))
	}
}
func TestExactCommit(cur realm, t *testing.T) {
	testkit.True(t, Commit("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
	testkit.False(t, Commit("main"))
	testkit.False(t, Commit("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
}
func TestExactSplitAndDust(cur realm, t *testing.T) {
	testkit.True(t, Share(60001, 3333) == 19998 && Share(40002, 3333) == 13332)
	for _, bps := range []int64{0, 1, 3333, 9999, 10000} {
		for _, amount := range []int64{0, 1, 60001, 40002, MaxAmount} {
			part := Share(amount, bps)
			testkit.True(t, part >= 0 && part <= amount && part+(amount-part) == amount)
		}
	}
}
func TestRejectAllocationOverflowAndInvalidPercent(cur realm, t *testing.T) {
	for _, pair := range [][2]int64{{-1, 1}, {MaxAmount + 1, 1}, {1, -1}, {1, 10001}} {
		testkit.False(t, ValidAllocation(pair[0], pair[1]))
	}
}
