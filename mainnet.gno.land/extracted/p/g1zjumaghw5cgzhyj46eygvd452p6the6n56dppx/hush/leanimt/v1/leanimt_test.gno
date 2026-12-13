package leanimt

import (
	"encoding/hex"
	"strconv"
	"testing"
)

func dec(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func TestRootsMatchSemaphoreGroup(t *testing.T) {
	var tree Tree
	if tree.Root() != nil || tree.Size() != 0 {
		t.Fatal("empty tree has a root")
	}
	for i, v := range vectors {
		if got := tree.Insert(dec(v[0])); got != i {
			t.Fatalf("index %d, want %d", got, i)
		}
		if got := hex.EncodeToString(tree.Root()); got != v[1] {
			t.Fatalf("after %d leaves: root %s, want %s", i+1, got, v[1])
		}
		if want, _ := strconv.Atoi(v[2]); tree.Depth() != want {
			t.Fatalf("after %d leaves: depth %d, want %d", i+1, tree.Depth(), want)
		}
		if tree.IndexOf(dec(v[0])) != i {
			t.Fatal("IndexOf")
		}
	}
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: no panic", name)
		}
	}()
	f()
}

func TestInsertRejects(t *testing.T) {
	var tree Tree
	tree.Insert(dec(vectors[0][0]))
	mustPanic(t, "duplicate", func() { tree.Insert(dec(vectors[0][0])) })
	mustPanic(t, "zero", func() { tree.Insert(make([]byte, 32)) })
	mustPanic(t, "short", func() { tree.Insert([]byte{1}) })
	p := dec("30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001")
	mustPanic(t, "not a field element", func() { tree.Insert(p) })
	if tree.Size() != 1 {
		t.Fatal("a rejected leaf was kept")
	}
}
