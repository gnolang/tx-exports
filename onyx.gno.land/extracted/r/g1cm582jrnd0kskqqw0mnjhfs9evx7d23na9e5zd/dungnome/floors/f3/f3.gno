// Package f3 is the Dungnome floor pack for F3, The AVL Vault.
//
// It teaches persistent state with avl.Tree. The player's vault methods run
// in the player's realm, so the data lands in the player's storage.
package f3

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Vault is what a solution implements.
type Vault interface {
	Set(key string, value int)
	Get(key string) (int, bool)
	Size() int
	Keys(offset, limit int) []string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run fills an empty vault with seeded writes (including overwrites), then
// checks Get, Size, sorted Keys and paging.
func (trial) Run(cur realm, hero string, solution any) string {
	v, ok := solution.(Vault)
	if !ok {
		return "solution does not implement Vault"
	}
	if n := v.Size(); n != 0 {
		return "the vault must be empty before the trial, Size() = " + strconv.Itoa(n)
	}
	s := floorkit.NewSeed(hero, "f3")
	expect := map[string]int{}
	for i := 0; i < 12; i++ { // 12 writes into 8 possible keys: overwrites happen
		k := "k" + strconv.Itoa(s.Intn(8))
		x := s.Intn(256)
		v.Set(k, x)
		expect[k] = x
	}
	keys := make([]string, 0, len(expect))
	for k := range expect {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	for _, k := range keys {
		if got, found := v.Get(k); !found || got != expect[k] {
			return "Get(" + strconv.Quote(k) + ") = " + strconv.Itoa(got) + ", want " + strconv.Itoa(expect[k])
		}
	}
	if _, found := v.Get("no-such-key"); found {
		return "Get(\"no-such-key\") must report not found"
	}
	if n := v.Size(); n != len(keys) {
		return "Size() = " + strconv.Itoa(n) + ", want " + strconv.Itoa(len(keys)) + " (overwrites must not add keys)"
	}
	if got := v.Keys(0, len(keys)); !same(got, keys) {
		return "Keys(0, " + strconv.Itoa(len(keys)) + ") = " + list(got) + ", want sorted " + list(keys)
	}
	if len(keys) >= 3 {
		if got := v.Keys(1, 2); !same(got, keys[1:3]) {
			return "Keys(1, 2) = " + list(got) + ", want " + list(keys[1:3])
		}
	}
	return ""
}

func same(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func list(xs []string) string { return "[" + strings.Join(xs, " ") + "]" }

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f3", Act: 2, Order: 3, XP: 100, Format: floorkit.FormatTodo,
	Title:     "The AVL Vault",
	Concept:   "Persistent state with avl.Tree",
	Interface: "Vault",
	Lore:      "Behind an iron door lies a vault that must remember everything, in order, forever.",
	Lesson: "Realm variables persist between transactions. For growing keyed data use `avl.Tree` " +
		"(`gno.land/p/nt/avl/v0`): keys stay sorted, so `IterateByOffset` gives you ordered pages. " +
		"Your vault's methods run in *your* realm, so the data is stored in your realm, not in the dungeon.",
	Iface: "type Vault interface {\n\tSet(key string, value int)\n\tGet(key string) (int, bool)\n\tSize() int\n\tKeys(offset, limit int) []string\n}",
	Starter: `package f3

import (
	"gno.land/p/nt/avl/v0"
	"{{CORE}}"
)

type vault struct{ t *avl.Tree }

func (v *vault) Set(k string, x int) { /* TODO: store x under k */ }

func (v *vault) Get(k string) (int, bool) {
	return 0, false // TODO: look k up; missing keys return (0, false)
}

func (v *vault) Size() int { return v.t.Size() }

func (v *vault) Keys(offset, limit int) []string {
	var out []string
	v.t.IterateByOffset(offset, limit, func(k string, _ any) bool {
		out = append(out, k)
		return false // false = keep going
	})
	return out
}

// Must be empty when you submit.
var myVault = &vault{t: avl.NewTree()}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f3", myVault)
}`,
	Hint: "`avl.Tree.Get(k)` returns the value as `any`, or `nil` when the key is missing; convert it with `x.(int)`.",
	Badge: []string{
		".bbbbbbbb.",
		"bnnnnnnnnb",
		"bnnnnnnnnb",
		"bbbbggbbbb",
		"bnnnggnnnb",
		"bnnnnnnnnb",
		"bnnnnnnnnb",
		"bbbbbbbbbb",
	},
}
