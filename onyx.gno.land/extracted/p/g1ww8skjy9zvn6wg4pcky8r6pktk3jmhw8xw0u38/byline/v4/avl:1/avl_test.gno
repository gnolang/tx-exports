package avl

import "testing"

func verifyAVLInvariants(t *testing.T, n *Node) (int8, int) {
	t.Helper()
	if n == nil {
		return 0, 0
	}
	lh, ls := verifyAVLInvariants(t, n.left)
	rh, rs := verifyAVLInvariants(t, n.right)
	bf := lh - rh
	if bf < -1 || bf > 1 {
		t.Fatalf("AVL balance violated at key %q: bf=%d", n.key, bf)
	}
	wantH := lh + 1
	if rh > lh {
		wantH = rh + 1
	}
	if n.height != wantH {
		t.Fatalf("height mismatch at %q: got %d want %d", n.key, n.height, wantH)
	}
	if n.size != ls+rs+1 {
		t.Fatalf("size mismatch at %q: got %d want %d", n.key, n.size, ls+rs+1)
	}
	if n.left != nil && n.left.key >= n.key {
		t.Fatalf("BST order violated left at %q", n.key)
	}
	if n.right != nil && n.right.key <= n.key {
		t.Fatalf("BST order violated right at %q", n.key)
	}
	return wantH, ls + rs + 1
}

func TestAVLInsertDeleteBalanceAndSortedIteration500(t *testing.T) {
	tr := NewTree()
	var seed uint64 = 0xABCDEF1234567890
	keys := make([]string, 0, 500)
	for i := 0; i < 500; i++ {
		seed = seed*6364136223846793005 + 1442695040888963407
		k := PadUint64((seed >> 16) % 100000)
		if !tr.Has(k) {
			keys = append(keys, k)
		}
		tr.Set(k, i)
	}
	if tr.Size() != len(keys) {
		t.Fatalf("size mismatch: got %d want %d", tr.Size(), len(keys))
	}
	if tr.Height() > 13 {
		t.Fatalf("AVL height exceeded O(log N) bound for 500 keys: %d", tr.Height())
	}
	verifyAVLInvariants(t, tr.root)

	prev := ""
	count := 0
	tr.Iterate("", "", func(k string, _ any) bool {
		if prev != "" && k <= prev {
			t.Fatalf("ascending order violated: %s <= %s", k, prev)
		}
		prev = k
		count++
		return false
	})
	if count != tr.Size() {
		t.Fatalf("iterate count mismatch: %d != %d", count, tr.Size())
	}

	for i := 0; i < len(keys)/2; i++ {
		_, removed := tr.Remove(keys[i])
		if !removed {
			t.Fatalf("expected key %q to be removed", keys[i])
		}
	}
	verifyAVLInvariants(t, tr.root)
	if tr.Size() != len(keys)-len(keys)/2 {
		t.Fatalf("post-delete size mismatch")
	}
}
