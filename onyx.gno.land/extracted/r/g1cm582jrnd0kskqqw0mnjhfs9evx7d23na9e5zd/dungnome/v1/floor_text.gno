package dungnome

// Konten belajar tiap lantai: lore, penjelasan konsep, dan kerangka realm
// siap salin. `{{REALM}}` diganti dengan path realm Dungnome saat render, dan
// `{{FLOOR}}` dengan ID lantai.

import "strings"

type floorText struct {
	Lore    string
	Lesson  string
	Iface   string // definisi interface (ditampilkan apa adanya)
	Starter string // kerangka realm pemain
	Hint    string
}

var texts = []floorText{
	{ // F1
		Lore: "A torch-lit hall. A stone gnome blocks the stairs and will only let you pass if you greet travellers properly.",
		Lesson: "Every realm is deployed under your own namespace `gno.land/r/<your-address>/...`. " +
			"Your realm calls Dungnome through a **crossing function**: `dungnome.Submit(cross(cur), ...)`. " +
			"Dungnome then calls *your* method with names it picks from a seed, so hardcoded answers fail.",
		Iface: "type Greeter interface {\n\tGreet(name string) string\n}",
		Starter: `package f1

import "{{REALM}}"

type greeter struct{}

// Greet must return exactly "Hello, <name>!"
func (greeter) Greet(name string) string {
	return "" // TODO
}

// Submit is what you call from your wallet (MsgCall).
func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "{{FLOOR}}", greeter{})
}`,
		Hint: "Mind the comma, the space and the exclamation mark.",
	},
	{ // F2
		Lore: "Murals cover the shrine walls, but they are blank. The shrine wants a page it can display.",
		Lesson: "`Render(path string) string` returns Markdown that gnoweb turns into a page. " +
			"Here you practise building Markdown as a string: a `# ` heading and `- ` list items, in order.",
		Iface: "type Shrine interface {\n\tPage(title string, items []string) string\n}",
		Starter: `package f2

import "{{REALM}}"

type shrine struct{}

// Page: first line "# <title>", then each item as "- <item>", in order.
func (shrine) Page(title string, items []string) string {
	out := ""
	// TODO
	return out
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "{{FLOOR}}", shrine{})
}`,
		Hint: "Separate lines with \"\\n\". Extra blank lines are fine.",
	},
	{ // F3
		Lore: "Behind an iron door lies a vault that must remember everything, in order, forever.",
		Lesson: "Realm variables persist between transactions. For growing keyed data use `avl.Tree` " +
			"(`gno.land/p/nt/avl/v0`): keys stay sorted, so `IterateByOffset` gives you ordered pages. " +
			"Your vault's methods run in *your* realm, so the data is stored in your realm, not in Dungnome.",
		Iface: "type Vault interface {\n\tSet(key string, value int)\n\tGet(key string) (int, bool)\n\tSize() int\n\tKeys(offset, limit int) []string\n}",
		Starter: `package f3

import (
	"gno.land/p/nt/avl/v0"
	"{{REALM}}"
)

type vault struct{ t *avl.Tree }

func (v *vault) Set(k string, x int)       { /* TODO */ }
func (v *vault) Get(k string) (int, bool)  { return 0, false /* TODO */ }
func (v *vault) Size() int                 { return 0 /* TODO */ }
func (v *vault) Keys(offset, limit int) []string {
	return nil // TODO: keys in sorted order, paged
}

// Must be empty when you submit.
var myVault = &vault{t: avl.NewTree()}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "{{FLOOR}}", myVault)
}`,
		Hint: "Overwriting a key must not change Size(). Missing keys return (0, false).",
	},
	{ // F4
		Lore: "A rope bridge over the abyss. The herald on the far side only trusts messages sealed by the dungeon itself.",
		Lesson: "Realms are composable: import another realm and call its public (non-crossing) functions. " +
			"Dungnome exports `Seal(msg string) string`; its secret salt lives only in Dungnome's state, so you must call it, not copy it.",
		Iface: "type Herald interface {\n\tAnnounce(msg string) string\n}",
		Starter: `package f4

import "{{REALM}}"

type herald struct{}

// Announce must return dungnome.Seal(msg).
func (herald) Announce(msg string) string {
	return "" // TODO
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "{{FLOOR}}", herald{})
}`,
		Hint: "One line is enough.",
	},
}

func starterCode(f *Floor) string {
	code := strings.ReplaceAll(texts[f.Index].Starter, "{{REALM}}", realmPath)
	return strings.ReplaceAll(code, "{{FLOOR}}", f.ID)
}
