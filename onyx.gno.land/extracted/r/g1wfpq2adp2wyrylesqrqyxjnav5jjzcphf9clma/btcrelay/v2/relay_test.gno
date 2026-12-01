package btcrelay

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// The default test clock predates the fixture headers; move it to Dec 2026.
func setClock() {
	testing.SetContext(testing.Context{Time: time.Unix(1796100000, 0)})
}

func TestSubmitRealHeaders(cur realm, t *testing.T) {
	setClock()
	// Batch 1 extends the tip (cached path).
	n := SubmitHeaders(cross(cur), checkpointHeight, strings.Join(fixtureSeq[:25], ""))
	if n != 25 {
		t.Fatalf("first batch stored %d, want 25", n)
	}
	assertCacheMatchesTree(t)
	// Batch 2 starts below the tip (tree path), skipping 5 known blocks.
	n = SubmitHeaders(cross(cur), checkpointHeight+20, strings.Join(fixtureSeq[20:30], ""))
	if n != 5 {
		t.Fatalf("second batch stored %d, want 5", n)
	}
	assertCacheMatchesTree(t)
	// Batch 3 extends the tip again, from the cache the tree path left behind.
	n = SubmitHeaders(cross(cur), checkpointHeight+30, strings.Join(fixtureSeq[30:], ""))
	if n != 10 {
		t.Fatalf("third batch stored %d, want 10", n)
	}
	assertCacheMatchesTree(t)
	height, hash := Tip()
	if height != checkpointHeight+40 || hash != fixtureLastHash {
		t.Fatalf("tip %d %s", height, hash)
	}
	if c := Confirmations(checkpointHeight+40, fixtureLastHash); c != 1 {
		t.Fatalf("tip confirmations %d", c)
	}
	if !strings.Contains(Render(""), fixtureLastHash[48:]) {
		t.Fatal("render misses tip")
	}
	// Resubmitting known blocks writes nothing.
	if n := SubmitHeaders(cross(cur), checkpointHeight, strings.Join(fixtureSeq[:10], "")); n != 0 {
		t.Fatalf("known blocks rewritten: %d", n)
	}
	if c := Confirmations(checkpointHeight+40, fixtureSeq[0][:64]); c != 0 {
		t.Fatal("wrong hash confirmed")
	}
}

func TestRejectTampered(cur realm, t *testing.T) {
	setClock()
	bad := []byte(fixtureSeq[0])
	// Change one hex digit of the nonce: proof-of-work no longer holds.
	if bad[159] == '0' {
		bad[159] = '1'
	} else {
		bad[159] = '0'
	}
	uassert.AbortsContains(t, cur, "hash does not meet target", func() {
		SubmitHeaders(cross(cur), checkpointHeight, string(bad))
	})
}

func TestRejectOrphan(cur realm, t *testing.T) {
	setClock()
	// Valid-looking bytes whose parent hash is unknown.
	orphan := fixtureSeq[39][:8] + strings.Repeat("ab", 32) + fixtureSeq[39][72:]
	uassert.AbortsContains(t, cur, "does not link to the block at parentHeight", func() {
		SubmitHeaders(cross(cur), checkpointHeight, orphan)
	})
}

func TestRejectBadHex(cur realm, t *testing.T) {
	uassert.AbortsContains(t, cur, "80-byte headers", func() {
		SubmitHeaders(cross(cur), checkpointHeight, "abcd")
	})
}

func TestRejectGap(cur realm, t *testing.T) {
	setClock()
	// Header 0 is already stored (tests share realm state), so it is skipped;
	// header 1 skips a block and must be rejected.
	uassert.AbortsContains(t, cur, "header 1 (", func() {
		SubmitHeaders(cross(cur), checkpointHeight, fixtureSeq[0]+fixtureSeq[2])
	})
}

// assertCacheMatchesTree checks that the cached tip and timestamps equal
// what the tree holds, so the fast path never sees stale data.
func assertCacheMatchesTree(t *testing.T) {
	t.Helper()
	if tip != get(tipHeight) {
		t.Fatalf("cached tip is not the tree's entry at %d", tipHeight)
	}
	want := recentTimes(tipHeight)
	if len(recent) != len(want) {
		t.Fatalf("recent has %d times, tree gives %d", len(recent), len(want))
	}
	for i := range want {
		if recent[i] != want[i] {
			t.Fatalf("recent[%d] = %d, tree gives %d", i, recent[i], want[i])
		}
	}
}
