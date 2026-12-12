package dungnome

// Act I, The Workshop. The quizzes themselves run in the web game (they are
// for learning, and an answer key on-chain would be public). What the chain
// checks is one proof per floor that differs for every hero and can only be
// found by using the tool the floor teaches.

import (
	"strconv"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
)

func initQuizFloors() {
	for _, info := range quizInfos {
		f := &floor{info: info, quiz: true, badge: badgeURI(info.Badge)}
		floorsByID.Set(info.ID, f)
		placeInTower(f)
	}
}

// quizAnswer returns the answer hero h must give on quiz floor id.
func quizAnswer(id string, h *Hero) string {
	switch id {
	case "o2":
		return runeWord(h.Addr)
	case "o3":
		return strconv.FormatInt(h.EnteredAt, 10)
	case "o4":
		return strconv.Itoa(forge(forgeNumber(h.Addr)))
	}
	panic("floor " + id + " has no answer to give") // o1 is cleared by Enter
}

// runeWord is the O2 answer: a phrase like "ember-moss-42", shown only on the
// hero's own rune page on gnoweb (Render "rune/<address>").
func runeWord(addr string) string {
	s := floorkit.SeedFrom(realmPath + "|rune|" + addr)
	return s.Word() + "-" + s.Word() + "-" + strconv.Itoa(s.Intn(100))
}

// forgeNumber is the hero's input for O4, between 1000 and 9999.
func forgeNumber(addr string) int {
	s := floorkit.SeedFrom(realmPath + "|forge|" + addr)
	return 1000 + (int(s.Byte())*256+int(s.Byte()))%9000
}

// forge is the function in the O4 snippet. The hero runs it locally with
// `gno test` and submits the result.
func forge(n int) int {
	x := n
	for i := 0; i < 12; i++ {
		x = (x*x + 7) % 99991
	}
	return x
}

const forgeSnippet = `package forge

import "testing"

func Forge(n int) int {
	x := n
	for i := 0; i < 12; i++ {
		x = (x*x + 7) % 99991
	}
	return x
}

func TestForge(t *testing.T) {
	t.Log(Forge(0)) // replace 0 with your forge number
}`

var quizInfos = []floorkit.Info{
	{
		ID: "o1", Act: 1, Order: 1, XP: quizXP, Format: floorkit.FormatTodo,
		Title:   "The Wanderer's Camp",
		Concept: "Chains, accounts, keys, transactions and gas",
		Lore:    "At the foot of the tower a gnome warms her hands by the fire. \"Nobody climbs without a name,\" she says. \"Sign the ledger, and the tower will remember you.\"",
		Lesson: "Your **address** (`g1...`) is derived from a key pair. The private key never leaves your wallet; it signs **transactions**, and every transaction pays **gas** in GNOT. " +
			"A `MsgCall` runs one public function of a realm. Your first one is `Enter`.",
		Hint: "Use the game wallet, or call `Enter` from gnoweb or `gnokey maketx call` with your own key.",
		Badge: []string{
			"....oo....",
			"...oggo...",
			"..ogggo...",
			"..oggggo..",
			".ooggggoo.",
			"..nnnnnn..",
			".nn.nn.nn.",
			"nn......nn",
		},
	},
	{
		ID: "o2", Act: 1, Order: 2, XP: quizXP, Format: floorkit.FormatTodo,
		Title:   "The Lookout Tower",
		Concept: "gnoweb, realm paths, p/ versus r/, reading source",
		Lore:    "From the lookout you can see every realm in the land. Somewhere among them a rune is carved with your name.",
		Lesson: "Every package lives at a path: `gno.land/p/...` is a **pure package** (no state), `gno.land/r/...` is a **realm** (state that persists). " +
			"gnoweb shows a realm's `Render` output at `/r/<path>`, the text after `:` is the path passed to `Render`, and `$source` shows its code.",
		Hint: "Open this realm in gnoweb and add `:rune/<your-address>` to the URL.",
		Badge: []string{
			"....ss....",
			"...ssss...",
			"...saas...",
			"...ssss...",
			"....ss....",
			"...ssss...",
			"..ssssss..",
			".ssssssss.",
		},
	},
	{
		ID: "o3", Act: 1, Order: 3, XP: quizXP, Format: floorkit.FormatTodo,
		Title:   "The Ledger Stone",
		Concept: "Blocks, explorers, fees, testnet versus mainnet",
		Lore:    "The ledger stone records every step ever taken in the tower. Yours is in there too, at a height only you can find.",
		Lesson: "Transactions are grouped into **blocks**, numbered by **height**. An explorer shows every transaction, its block, its gas used and its fee. " +
			"This tower runs on a **testnet**: the tokens are free and the chain can be reset; mainnet is where real value lives.",
		Hint: "Look up your address in a block explorer and find the block of your `Enter` transaction.",
		Badge: []string{
			".bbbbbbbb.",
			"bssssssssb",
			"bskkskkssb",
			"bssssssssb",
			"bskkkskssb",
			"bssssssssb",
			"bbbbbbbbbb",
			"..........",
		},
	},
	{
		ID: "o4", Act: 1, Order: 4, XP: quizXP, Format: floorkit.FormatTodo,
		Title:   "The Forge",
		Concept: "The local toolchain: gno test, gnodev, gnokey",
		Lore:    "The forge is cold until you light it yourself. Bring your number, strike the anvil, and read what the sparks say.",
		Lesson: "Builders work locally first: `gno test` runs unit tests and filetests, `gnodev` starts a local chain with gnoweb that reloads on every save, and `gnokey` signs transactions from the command line. " +
			"Save the snippet as `forge_test.gno`, put your forge number in it and run `gno test -v .`.",
		Starter: forgeSnippet,
		Hint:    "Your forge number is on your hero card. The answer is the number the test logs.",
		Badge: []string{
			"..o.o.o...",
			"...ooo....",
			"..........",
			"xxxxxxxxx.",
			".xxxxxxxxx",
			"...xxxx...",
			"..xxxxxx..",
			".xxxxxxxx.",
		},
	},
}
