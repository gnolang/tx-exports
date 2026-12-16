package packed

import (
	"strconv"
	"strings"
	"testing"
)

// model is the reference: a sorted slice of entries.
type entry struct{ key, value string }

type model struct{ entries []entry }

func (md *model) index(key string) (int, bool) {
	for i, item := range md.entries {
		if item.key == key {
			return i, true
		}
		if item.key > key {
			return i, false
		}
	}
	return len(md.entries), false
}

func (md *model) set(key, value string) bool {
	i, found := md.index(key)
	if found {
		md.entries[i].value = value
		return true
	}
	md.entries = append(md.entries, entry{})
	copy(md.entries[i+1:], md.entries[i:])
	md.entries[i] = entry{key, value}
	return false
}

func (md *model) remove(key string) (string, bool) {
	i, found := md.index(key)
	if !found {
		return "", false
	}
	value := md.entries[i].value
	md.entries = append(md.entries[:i], md.entries[i+1:]...)
	return value, true
}

// rng is a small deterministic generator, so that a failure replays.
type rng struct{ state uint64 }

func (random *rng) next(entryCount int) int {
	random.state = random.state*6364136223846793005 + 1442695040888963407
	return int((random.state >> 33) % uint64(entryCount))
}

func keyOf(random *rng) string {
	// Keys of different lengths and shared prefixes, as addresses and ids are.
	return "k" + strconv.Itoa(random.next(400)) + strings.Repeat("x", random.next(3))
}

func valueOf(random *rng) string {
	return strings.Repeat("v", random.next(120)) + strconv.Itoa(random.next(1000))
}

func checkSame(t *testing.T, packedMap *Map, md *model) {
	t.Helper()
	if packedMap.Size() != len(md.entries) {
		t.Fatalf("size %d, want %d", packedMap.Size(), len(md.entries))
	}
	i := 0
	packedMap.Iterate(func(key, value string) bool {
		if i >= len(md.entries) || md.entries[i].key != key || md.entries[i].value != value {
			t.Fatalf("entry %d is %q=%q, want %v", i, key, value, md.entries[i])
		}
		i++
		return false
	})
	if i != len(md.entries) {
		t.Fatalf("iterated %d entries, want %d", i, len(md.entries))
	}
	for j, item := range md.entries {
		value, ok := packedMap.Get(item.key)
		if !ok || value != item.value {
			t.Fatalf("Get(%q) = %q, %v; want %q", item.key, value, ok, item.value)
		}
		if idx, ok := packedMap.IndexOf(item.key); !ok || idx != j {
			t.Fatalf("IndexOf(%q) = %d, %v; want %d", item.key, idx, ok, j)
		}
	}
}

func TestMatchesModel(t *testing.T) {
	var packedMap Map
	md := &model{}
	random := &rng{state: 42}
	for step := 0; step < 2000; step++ {
		key := keyOf(random)
		if random.next(4) == 0 {
			gotV, gotOK := packedMap.Remove(key)
			wantV, wantOK := md.remove(key)
			if gotV != wantV || gotOK != wantOK {
				t.Fatalf("step %d: Remove(%q) = %q, %v; want %q, %v", step, key, gotV, gotOK, wantV, wantOK)
			}
		} else {
			value := valueOf(random)
			if got, want := packedMap.Set(key, value), md.set(key, value); got != want {
				t.Fatalf("step %d: Set(%q) updated = %v, want %v", step, key, got, want)
			}
		}
		if step%500 == 0 {
			checkSame(t, &packedMap, md)
		}
	}
	checkSame(t, &packedMap, md)
	if packedMap.pages.Size() < 3 {
		t.Fatalf("the map should have split into several pages, has %d", packedMap.pages.Size())
	}
}

func TestOffsets(t *testing.T) {
	var packedMap Map
	md := &model{}
	random := &rng{state: 7}
	for i := 0; i < 600; i++ {
		key := keyOf(random)
		value := valueOf(random)
		packedMap.Set(key, value)
		md.set(key, value)
	}
	entryCount := len(md.entries)
	for _, window := range [][2]int{{0, 5}, {3, 10}, {entryCount - 4, 10}, {entryCount, 3}, {37, 200}, {0, entryCount}} {
		offset, count := window[0], window[1]
		var got []string
		packedMap.IterateByOffset(offset, count, func(key, _ string) bool {
			got = append(got, key)
			return false
		})
		var want []string
		for i := offset; i < entryCount && i < offset+count; i++ {
			want = append(want, md.entries[i].key)
		}
		if strings.Join(got, ",") != strings.Join(want, ",") {
			t.Fatalf("IterateByOffset(%d, %d) = %v, want %v", offset, count, got, want)
		}
		got = nil
		packedMap.ReverseIterateByOffset(offset, count, func(key, _ string) bool {
			got = append(got, key)
			return false
		})
		want = nil
		for i := entryCount - 1 - offset; i >= 0 && i > entryCount-1-offset-count; i-- {
			want = append(want, md.entries[i].key)
		}
		if strings.Join(got, ",") != strings.Join(want, ",") {
			t.Fatalf("ReverseIterateByOffset(%d, %d) = %v, want %v", offset, count, got, want)
		}
	}
	// A callback that returns true stops the walk.
	seen := 0
	packedMap.Iterate(func(_, _ string) bool {
		seen++
		return seen == 3
	})
	if seen != 3 {
		t.Fatalf("the walk went on after the callback stopped it: %d", seen)
	}
}

func TestEmptyAndMissing(t *testing.T) {
	var packedMap Map
	if _, ok := packedMap.Get("a"); ok {
		t.Fatal("an empty map has no entry")
	}
	if _, ok := packedMap.Remove("a"); ok {
		t.Fatal("an empty map removes nothing")
	}
	if _, ok := packedMap.IndexOf("a"); ok {
		t.Fatal("an empty map has no position")
	}
	packedMap.Set("b", "")
	if value, ok := packedMap.Get("b"); !ok || value != "" {
		t.Fatal("an empty value is a value")
	}
	if _, ok := packedMap.Get(""); ok {
		t.Fatal("the empty key is never set")
	}
	packedMap.Remove("b")
	if packedMap.Size() != 0 || packedMap.Has("b") {
		t.Fatal("the map should be empty again")
	}
	packedMap.Set("c", "1")
	if value, _ := packedMap.Get("c"); value != "1" {
		t.Fatal("the first page works again once emptied")
	}
}

func TestRefusesTheEmptyKey(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("Set with an empty key should panic")
		}
	}()
	var packedMap Map
	packedMap.Set("", "v")
}

func TestAnyCharacter(t *testing.T) {
	var packedMap Map
	packedMap.Set("a\tb\nc|d", "x\ny\tz")
	if value, ok := packedMap.Get("a\tb\nc|d"); !ok || value != "x\ny\tz" {
		t.Fatal("keys and values may hold any character")
	}
}
