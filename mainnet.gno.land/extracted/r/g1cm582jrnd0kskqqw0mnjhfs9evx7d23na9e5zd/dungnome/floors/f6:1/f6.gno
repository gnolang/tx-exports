// Package f6 is the Dungnome floor pack for F6, The Coin Mint.
//
// It teaches creating a GRC20 token with gno.land/p/nt/grc20/v0: the player
// creates the token in their realm's init and mints a fixed supply to their
// own address. The checker only reads the token.
package f6

import (
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

const (
	wantSymbol = "GNOME"
	wantSupply = 1000
)

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run checks the player's token: created by the player's own realm, symbol
// GNOME, and the whole supply of 1000 held by the player.
func (trial) Run(cur realm, hero string, solution any) string {
	tok, ok := solution.(*grc20.Token)
	if !ok || tok == nil {
		return "solution must be your *grc20.Token"
	}
	// A token's ID starts with the path of the realm that created it, so a
	// player cannot hand in a token someone else made.
	if !strings.HasPrefix(tok.ID(), "gno.land/r/"+hero+"/") {
		return "the token must be created by your own realm, got a token from " + strconv.Quote(tok.ID())
	}
	if tok.GetSymbol() != wantSymbol {
		return "the token symbol must be " + strconv.Quote(wantSymbol) + ", got " + strconv.Quote(tok.GetSymbol())
	}
	if got := tok.BalanceOf(address(hero)); got != wantSupply {
		return "your address must hold " + strconv.Itoa(wantSupply) + " " + wantSymbol + ", it holds " + strconv.FormatInt(got, 10)
	}
	if got := tok.TotalSupply(); got != wantSupply {
		return "the total supply must be exactly " + strconv.Itoa(wantSupply) + ", got " + strconv.FormatInt(got, 10)
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f6", Act: 3, Order: 2, XP: 150, Format: floorkit.FormatTodo,
	Title:     "The Coin Mint",
	Concept:   "Create a GRC20 token",
	Interface: "*grc20.Token",
	Lore:      "Deep in the tower the old mint still glows. Strike a coin of your own and the mint master will weigh it.",
	Lesson: "GRC20 is Gno's fungible token standard, in `gno.land/p/nt/grc20/v0`. `grc20.NewToken(name, symbol, decimals, id, cur)` " +
		"returns the public `*Token` and a `*PrivateLedger` that only your realm should keep; the ledger mints, burns and moves balances. " +
		"Create the token in `init(cur realm)`, which runs once when the realm is deployed. GRC20 also emits events (`NewToken`, `Transfer`) " +
		"that indexers read; on-chain code cannot read events.",
	Iface: "// Submit your token itself: a *grc20.Token\n// symbol \"GNOME\", 1000 minted to your address, total supply 1000",
	Starter: `package f6

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
	"{{CORE}}"
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
)

// init runs once, when this realm is deployed. cur is this realm.
func init(cur realm) {
	// TODO: create the token "Gnome Gold", symbol "GNOME", 0 decimals, id 0:
	//   Token, ledger = grc20.NewToken(name, symbol, decimals, 0, cur)

	// TODO: mint 1000 to your own address. During init, the deployer is
	// unsafe.OriginCaller().
	_ = unsafe.OriginCaller
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f6", Token)
}`,
	Hint: "`ledger.Mint(unsafe.OriginCaller(), 1000)` mints to the deployer. Mint returns an error you can check.",
	Badge: []string{
		"..gggggg..",
		".goooooog.",
		"googgggoog",
		"gogoooogog",
		"gogoooogog",
		"googgggoog",
		".goooooog.",
		"..gggggg..",
	},
}
