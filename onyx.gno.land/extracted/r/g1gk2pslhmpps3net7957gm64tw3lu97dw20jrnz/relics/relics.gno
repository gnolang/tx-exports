// Package relics is "Tavern Relics", a demo GRC721 collection for the
// Hushbid auction house. Anyone can mint a few relics for free and put
// them up for a sealed-bid auction.
package relics

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/house"
)

const (
	MaxSupply      = 999
	MaxPerAddress  = 3
	CollectionName = "Tavern Relics"
	Symbol         = "RELIC"
)

var (
	Token         *grc721.Token
	ledger        *grc721.PrivateLedger
	teller        grc721.Teller
	CollectionKey string
	selfPath      string
	minted        int
	mintedBy      avl.Tree // address -> int
)

var adjectives = []string{"Rusty", "Gilded", "Cursed", "Foaming", "Ancient", "Whispering", "Cracked", "Lucky", "Smoky", "Enchanted", "Drunken", "Royal"}
var items = []string{"Tankard", "Dagger", "Lute", "Bar Stool", "Dice", "Candle", "Key", "Map", "Barrel", "Horn", "Ring", "Lantern"}
var icons = []string{"🍺", "🗡️", "🪕", "🪑", "🎲", "🕯️", "🗝️", "🗺️", "🛢️", "📯", "💍", "🏮"}

func init(cur realm) {
	Token, ledger = grc721.NewToken(CollectionName, Symbol, 0, cur)
	teller = ledger.CallerTeller()
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	CollectionKey = house.RegisterCollection(cross(cur), Token)
}

// Mint gives the caller a new relic (free, max 3 per address).
func Mint(cur realm) string {
	caller := cur.Previous().Address()
	if minted >= MaxSupply {
		panic("all relics have been found")
	}
	n := 0
	if v := mintedBy.Get(caller.String()); v != nil {
		n = v.(int)
	}
	if n >= MaxPerAddress {
		panic("you already carry 3 relics; auction one off first")
	}
	minted++
	tid := grc721.TokenID(strconv.Itoa(minted))
	checkErr(ledger.Mint(caller, tid))
	mintedBy.Set(caller.String(), n+1)
	return string(tid)
}

// Approve lets `to` move relic tid. Approve house.Address() before listing.
func Approve(cur realm, to address, tid string) {
	checkErr(teller.Approve(0, cur, to, grc721.TokenID(tid)))
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	checkErr(teller.SetApprovalForAll(0, cur, operator, approved))
}

func TransferFrom(cur realm, from, to address, tid string) {
	checkErr(teller.TransferFrom(0, cur, from, to, grc721.TokenID(tid)))
}

func OwnerOf(tid string) address {
	owner, err := Token.OwnerOf(grc721.TokenID(tid))
	checkErr(err)
	return owner
}

func BalanceOf(owner address) int64 {
	n, err := Token.BalanceOf(owner)
	checkErr(err)
	return n
}

// Name returns the relic's display name, e.g. "🍺 Rusty Tankard".
func Name(tid string) string {
	n, err := strconv.Atoi(tid)
	if err != nil || n <= 0 {
		return "Unknown relic"
	}
	i := n - 1
	return icons[i%len(items)] + " " + adjectives[(i/len(items))%len(adjectives)] + " " + items[i%len(items)]
}

func Render(path string) string {
	if strings.HasPrefix(path, "owner/") {
		return renderOwner(address(strings.TrimPrefix(path, "owner/")))
	}
	var sb strings.Builder
	sb.WriteString("# 🍺 Tavern Relics\n\n")
	sb.WriteString("Odd trinkets left behind by gnomes. Mint one for free, then sell it at the ")
	sb.WriteString("[Hushbid auction house](" + house.Path() + ").\n\n")
	sb.WriteString(ufmt.Sprintf("Found: **%d / %d** · [Mint a relic](%s$help&func=Mint)\n\n", minted, MaxSupply, selfPath))
	sb.WriteString("To sell: `Approve(" + house.Address().String() + ", <tokenID>)` then ")
	sb.WriteString("`house.CreateAuction(\"" + CollectionKey + "\", <tokenID>, ...)`\n\n")
	start := minted - 11
	if start < 1 {
		start = 1
	}
	if minted > 0 {
		sb.WriteString("## Latest finds\n\n| # | Relic | Holder |\n|---|---|---|\n")
		for i := minted; i >= start; i-- {
			tid := strconv.Itoa(i)
			owner, _ := Token.OwnerOf(grc721.TokenID(tid))
			holder := owner.String()
			if owner == house.Address() {
				holder = "🔨 at auction"
			}
			sb.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", tid, Name(tid), holder))
		}
	}
	return sb.String()
}

func renderOwner(owner address) string {
	n, err := Token.BalanceOf(owner)
	if err != nil {
		return "invalid address"
	}
	return ufmt.Sprintf("# %s\n\nholds %d relic(s).", owner, n)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
