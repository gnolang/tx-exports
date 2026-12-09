package lineage

import (
	"strings"
	"testing"
)

// dump renders a Reader's merged range as "k=v k=v", in the order walked.
func dump(r Reader, start, end string, reverse bool) string {
	var parts []string
	cb := func(k, v string) bool {
		parts = append(parts, k+"="+v)
		return false
	}
	if reverse {
		r.ReverseIterate(start, end, cb)
	} else {
		r.Iterate(start, end, cb)
	}
	return strings.Join(parts, " ")
}

func mustSet(t *testing.T, m *Map, kv ...string) {
	t.Helper()
	for i := 0; i+1 < len(kv); i += 2 {
		if err := m.Set(kv[i], kv[i+1]); err != nil {
			t.Fatalf("Set(%s): %s", kv[i], err.Error())
		}
	}
}

func TestRootReadWrite(t *testing.T) {
	m := New()
	mustSet(t, m, "b", "2", "a", "1", "c", "3")
	if v, ok := m.Get("b"); !ok || v != "2" {
		t.Errorf("Get(b) = %q %v", v, ok)
	}
	// A value that looks like the tombstone marker is still a value.
	mustSet(t, m, "d", "-")
	if v, ok := m.Get("d"); !ok || v != "-" {
		t.Errorf("a stored %q must not read as a tombstone, got %q %v", "-", v, ok)
	}
	if changed, _ := m.Delete("d"); !changed {
		t.Errorf("Delete(d) on a root must remove it")
	}
	if m.Set("", "x") == nil {
		t.Errorf("an empty key must be refused")
	}
	if got := m.LocalSize(); got != 3 {
		t.Errorf("a root deletes instead of writing tombstones: LocalSize = %d, want 3", got)
	}
}

func TestMergedIteration(t *testing.T) {
	parent := New()
	mustSet(t, parent, "a", "pa", "b", "pb", "c", "pc", "e", "pe")
	child, err := NewChild(parent.View(), Follow)
	if err != nil {
		t.Fatal(err.Error())
	}
	mustSet(t, child, "b", "cb", "d", "cd", "f", "cf")
	if _, err := child.Delete("c"); err != nil {
		t.Fatal(err.Error())
	}

	cases := []struct {
		name       string
		start, end string
		reverse    bool
		want       string
	}{
		{"all", "", "", false, "a=pa b=cb d=cd e=pe f=cf"},
		{"all reversed", "", "", true, "f=cf e=pe d=cd b=cb a=pa"},
		{"range", "b", "e", false, "b=cb d=cd"},
		{"range reversed, end exclusive", "b", "e", true, "d=cd b=cb"},
		{"open end", "d", "", false, "d=cd e=pe f=cf"},
		{"open start reversed", "", "c", true, "b=cb a=pa"},
		{"empty range", "x", "z", false, ""},
	}
	for _, c := range cases {
		if got := dump(child, c.start, c.end, c.reverse); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}

	// The tombstone masks c here and nowhere else.
	if child.Has("c") {
		t.Errorf("the child deleted c, it must not see it")
	}
	if !parent.Has("c") {
		t.Errorf("a child's delete must never reach the parent")
	}
	// Follow: a parent write after attach is visible unless overridden.
	mustSet(t, parent, "g", "pg", "b", "pb2")
	if v, _ := child.Get("g"); v != "pg" {
		t.Errorf("follow must see the parent's later write, got %q", v)
	}
	if v, _ := child.Get("b"); v != "cb" {
		t.Errorf("the child's own b must win, got %q", v)
	}
}

func TestStopEarly(t *testing.T) {
	parent := New()
	mustSet(t, parent, "a", "1", "c", "3")
	child, _ := NewChild(parent.View(), Follow)
	mustSet(t, child, "b", "2", "d", "4")
	n := 0
	stopped := child.Iterate("", "", func(k, v string) bool {
		n++
		return n == 2
	})
	if !stopped || n != 2 {
		t.Errorf("stopped=%v after %d keys, want true after 2", stopped, n)
	}
}

func TestDepthBound(t *testing.T) {
	var r Reader = New().View()
	for d := 2; d <= MaxDepth; d++ {
		m, err := NewChild(r, Follow)
		if err != nil {
			t.Fatalf("depth %d: %s", d, err.Error())
		}
		if m.Depth() != d {
			t.Fatalf("depth = %d, want %d", m.Depth(), d)
		}
		r = m.View()
	}
	if _, err := NewChild(r, Follow); err == nil {
		t.Errorf("a chain deeper than MaxDepth must be refused")
	}
	if _, err := NewChild(nil, Follow); err == nil {
		t.Errorf("a nil parent must be refused")
	}
	if _, err := NewChild(New().View(), Root); err == nil {
		t.Errorf("a child cannot be a root")
	}
}

func TestLifecycle(t *testing.T) {
	type step struct {
		op   string
		arg  string
		ok   bool
		want State
	}
	cases := []struct {
		name  string
		steps []step
	}{
		{"pause then resume", []step{
			{"pause", "heir", true, Paused},
			{"set", "", false, Paused},
			{"resume", "", true, Live},
			{"set", "", true, Live},
		}},
		{"pause needs an heir", []step{
			{"pause", "", false, Live},
		}},
		{"no resume after the heir acted", []step{
			{"pause", "heir", true, Paused},
			{"free", "heir", true, Paused},
			{"resume", "", false, Paused},
			{"freeze", "", false, Paused},
		}},
		{"freeze is forever", []step{
			{"freeze", "", true, Frozen},
			{"set", "", false, Frozen},
			{"delete", "", false, Frozen},
			{"pause", "heir", false, Frozen},
			{"resume", "", false, Frozen},
			{"free", "heir", false, Frozen},
			{"freeze", "", false, Frozen},
		}},
		{"a paused map cannot be frozen", []step{
			{"pause", "heir", true, Paused},
			{"freeze", "", false, Paused},
		}},
	}
	for _, c := range cases {
		m := New()
		mustSet(t, m, "k1", "v1", "k2", "v2")
		for i, s := range c.steps {
			var err error
			switch s.op {
			case "pause":
				err = m.Pause(s.arg)
			case "resume":
				err = m.Resume()
			case "freeze":
				err = m.Freeze()
			case "set":
				err = m.Set("k3", "v3")
			case "delete":
				_, err = m.Delete("k1")
			case "free":
				err = m.Free(s.arg, "k1")
			}
			if (err == nil) != s.ok {
				t.Errorf("%s, step %d (%s): err = %v, want ok=%v", c.name, i, s.op, err, s.ok)
			}
			if m.State() != s.want {
				t.Errorf("%s, step %d (%s): state = %s, want %s", c.name, i, s.op, m.State().String(), s.want.String())
			}
		}
	}
}

func TestHeirPowers(t *testing.T) {
	m := New()
	mustSet(t, m, "a", "1", "b", "2", "c", "3", "d", "4", "e", "5")
	if err := m.Pause("gno.land/r/x/heir"); err != nil {
		t.Fatal(err.Error())
	}

	// A stranger can neither free nor migrate.
	if m.Free("gno.land/r/x/stranger", "a") == nil {
		t.Errorf("a stranger must not free")
	}
	if _, err := m.Migrate("gno.land/r/x/stranger", 1); err == nil {
		t.Errorf("a stranger must not migrate")
	}
	if m.Free("", "a") == nil {
		t.Errorf("an empty caller must never match")
	}

	// Free removes one key, and only an existing one.
	if err := m.Free("gno.land/r/x/heir", "a"); err != nil {
		t.Errorf("heir Free: %s", err.Error())
	}
	if m.Free("gno.land/r/x/heir", "a") == nil {
		t.Errorf("freeing a missing key must fail")
	}

	// Migrate is bounded and hands over lowest keys first, deleting them.
	if _, err := m.Migrate("gno.land/r/x/heir", MaxMigrate+1); err == nil {
		t.Errorf("migrate above MaxMigrate must be refused")
	}
	got, err := m.Migrate("gno.land/r/x/heir", 3)
	if err != nil || len(got) != 3 || got[0].Key != "b" || got[2].Key != "d" {
		t.Fatalf("Migrate(3) = %v, %v", got, err)
	}
	if m.Has("b") || !m.Has("e") || m.LocalSize() != 1 {
		t.Errorf("migrated entries must be gone, the rest kept")
	}
	rest, _ := m.Migrate("gno.land/r/x/heir", 10)
	if len(rest) != 1 || rest[0].Key != "e" {
		t.Errorf("second Migrate = %v", rest)
	}
	empty, _ := m.Migrate("gno.land/r/x/heir", 10)
	if len(empty) != 0 {
		t.Errorf("a flattened map migrates nothing, got %v", empty)
	}
	// The heir never gains a write.
	if m.Set("z", "1") == nil {
		t.Errorf("nobody writes a paused map, the heir included")
	}
}

func TestMigrateIntoFollowingHeir(t *testing.T) {
	// grand <- parent (paused, holds a value and a tombstone) <- heir
	grand := New()
	mustSet(t, grand, "masked", "g", "kept", "g")
	parent, _ := NewChild(grand.View(), Follow)
	mustSet(t, parent, "own", "p", "kept", "p")
	parent.Delete("masked")
	heir, _ := NewChild(parent.View(), Follow)
	mustSet(t, heir, "kept", "h") // the heir's own write is newer

	before := dump(heir, "", "", false)
	parent.Pause("heir")
	for {
		batch, err := parent.Migrate("heir", 2)
		if err != nil {
			t.Fatal(err.Error())
		}
		if len(batch) == 0 {
			break
		}
		if _, err := heir.Absorb(batch); err != nil {
			t.Fatal(err.Error())
		}
	}
	if parent.LocalSize() != 0 {
		t.Errorf("the paused parent must end empty, has %d", parent.LocalSize())
	}
	if after := dump(heir, "", "", false); after != before {
		t.Errorf("migration must not change what the heir reads:\nbefore %s\nafter  %s", before, after)
	}
	if heir.Has("masked") {
		t.Errorf("the tombstone must travel while the grandparent still holds the key")
	}
}

func TestFrozenManyChildren(t *testing.T) {
	root := New()
	mustSet(t, root, "a", "1")
	root.Freeze()
	c1, _ := NewChild(root.View(), Follow)
	c2, _ := NewChild(root.View(), Follow)
	mustSet(t, c1, "b", "c1")
	mustSet(t, c2, "b", "c2")
	c2.Delete("a")
	if dump(c1, "", "", false) != "a=1 b=c1" || dump(c2, "", "", false) != "b=c2" {
		t.Errorf("children of a frozen map are independent: %q / %q",
			dump(c1, "", "", false), dump(c2, "", "", false))
	}
	if dump(root, "", "", false) != "a=1" {
		t.Errorf("no child reaches a frozen root")
	}
}

func TestSnapshotsAndPins(t *testing.T) {
	m := New()
	mustSet(t, m, "a", "1", "b", "2")
	id, err := m.Snapshot()
	if err != nil {
		t.Fatal(err.Error())
	}
	pin := m.Pin()
	snap, _ := m.SnapshotReader(id)
	follow, _ := NewChild(m.View(), Follow)
	pinned, _ := NewChild(snap, Pinned)

	mustSet(t, m, "a", "changed", "c", "3")
	m.Delete("b")

	cases := []struct {
		name string
		r    Reader
		want string
	}{
		{"live view", m.View(), "a=changed c=3"},
		{"follow child", follow, "a=changed c=3"},
		{"kept snapshot", snap, "a=1 b=2"},
		{"pinned child", pinned, "a=1 b=2"},
		{"caller-held pin", pin, "a=1 b=2"},
	}
	for _, c := range cases {
		if got := dump(c.r, "", "", false); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}

	if err := m.DropSnapshot(id); err != nil {
		t.Errorf("DropSnapshot: %s", err.Error())
	}
	if _, err := m.SnapshotReader(id); err == nil {
		t.Errorf("a dropped snapshot must not be readable")
	}
	for i := 0; i < MaxSnapshots; i++ {
		if _, err := m.Snapshot(); err != nil {
			t.Fatalf("snapshot %d: %s", i, err.Error())
		}
	}
	if _, err := m.Snapshot(); err == nil {
		t.Errorf("more than MaxSnapshots pins must be refused")
	}
}

func TestJoin(t *testing.T) {
	base := New()
	mustSet(t, base, "a", "base-a", "b", "base-b")
	ext := New()
	mustSet(t, ext, "b", "ext-b", "c", "ext-c")
	j := Join(base.View(), ext.View())

	if p := j.Get("b"); !p.HasBase || !p.HasExt || p.Base != "base-b" || p.Ext != "ext-b" {
		t.Errorf("Get(b) = %v", p)
	}
	if p := j.Get("a"); !p.HasBase || p.HasExt {
		t.Errorf("Get(a) = %v", p)
	}

	var walk []string
	j.Iterate("", "", func(k string, p Pair) bool {
		walk = append(walk, k+":"+p.Base+"|"+p.Ext)
		return false
	})
	if got := strings.Join(walk, " "); got != "a:base-a| b:base-b|ext-b c:|ext-c" {
		t.Errorf("Join walk = %q", got)
	}

	// The base keeps receiving writes and the join sees them at once.
	mustSet(t, base, "c", "base-c")
	if p := j.Get("c"); p.Base != "base-c" || p.Ext != "ext-c" {
		t.Errorf("a base write must show through the join, got %v", p)
	}

	var rev []string
	j.ReverseIterate("", "", func(k string, p Pair) bool {
		rev = append(rev, k)
		return false
	})
	if got := strings.Join(rev, ""); got != "cba" {
		t.Errorf("reverse join = %q", got)
	}
}
