// Package relics is "Tavern Relics", a demo GRC721 collection for the
// Hushbid auction house. Anyone can mint a few relics for free and put
// them up for a sealed-bid auction. Every relic has generated SVG art and
// a rarity, both derived from its token ID.
package relics

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/house/v1"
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
	holdings      = &ownerIndex{}
)

// ownerIndex keeps owner -> token IDs current on every mint and transfer,
// so "what do I hold?" is a lookup, not a scan of the whole supply.
type ownerIndex struct {
	byOwner avl.Tree // address -> *avl.Tree (tid -> true)
}

func (ix *ownerIndex) ExtensionKind() string { return "relics.ownerIndex" }

func (ix *ownerIndex) OnMint(to address, tid grc721.TokenID) { ix.add(to, tid) }

func (ix *ownerIndex) OnTransfer(from, to address, tid grc721.TokenID) {
	ix.remove(from, tid)
	ix.add(to, tid)
}

func (ix *ownerIndex) OnBurn(tid grc721.TokenID) {}

func (ix *ownerIndex) add(owner address, tid grc721.TokenID) {
	var set *avl.Tree
	if v := ix.byOwner.Get(owner.String()); v != nil {
		set = v.(*avl.Tree)
	} else {
		set = avl.NewTree()
		ix.byOwner.Set(owner.String(), set)
	}
	set.Set(padID(string(tid)), true)
}

func (ix *ownerIndex) remove(owner address, tid grc721.TokenID) {
	if v := ix.byOwner.Get(owner.String()); v != nil {
		v.(*avl.Tree).Remove(padID(string(tid)))
	}
}

func (ix *ownerIndex) tokensOf(owner address) []string {
	var out []string
	if v := ix.byOwner.Get(owner.String()); v != nil {
		v.(*avl.Tree).Iterate("", "", func(k string, _ any) bool {
			out = append(out, strings.TrimLeft(k, "0"))
			return false
		})
	}
	return out
}

func init(cur realm) {
	Token, ledger = grc721.NewToken(CollectionName, Symbol, 0, cur)
	ledger.RegisterExtension(holdings)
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
		panic("you already found 3 relics; auction one off instead")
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

// TokensOf lists the relic IDs owner holds, in ID order.
func TokensOf(owner address) []string { return holdings.tokensOf(owner) }

func Minted() int { return minted }

// Render routes:
//
//	""                 gallery
//	"relic/<id>"       one relic with its art
//	"svg/<id>"         raw SVG (for web clients)
//	"api/relic/<id>"   JSON
//	"api/owner/<addr>" JSON list of an owner's relics
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "relic/"):
		return renderRelic(strings.TrimPrefix(path, "relic/"))
	case strings.HasPrefix(path, "svg/"):
		id := strings.TrimPrefix(path, "svg/")
		if !exists(id) {
			return ""
		}
		return Art(id)
	case strings.HasPrefix(path, "api/relic/"):
		return relicJSON(strings.TrimPrefix(path, "api/relic/"))
	case strings.HasPrefix(path, "api/owner/"):
		return ownerJSON(address(strings.TrimPrefix(path, "api/owner/")))
	}
	return "# 404\n\n[Back to the relics](" + selfPath + ")"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# 🍺 Tavern Relics\n\n")
	sb.WriteString("Odd trinkets left behind by gnomes. Find one for free, then sell it at the ")
	sb.WriteString("[Hushbid auction house](" + house.Path() + ") where every bid stays sealed.\n\n")
	sb.WriteString(ufmt.Sprintf("**%d / %d found** · Common, ✨ Rare and 👑 Legendary\n\n", minted, MaxSupply))
	sb.WriteString(`<gno-button href="` + selfPath + `$help&func=Mint" label="Find a relic (free)" />` + "\n\n")
	if minted == 0 {
		sb.WriteString("_Nothing found yet. Be the first._\n")
		return sb.String()
	}
	sb.WriteString("## Latest finds\n\n")
	var ids []string
	for i := minted; i >= 1 && len(ids) < 6; i-- {
		ids = append(ids, strconv.Itoa(i))
	}
	writeCards(&sb, ids)
	sb.WriteString("\nTo sell from the CLI: `Approve(" + house.Address().String() + ", <id>)`, then `CreateAuction(\"" + CollectionKey + "\", <id>, ...)` on the house. The [Bidding Desk](https://hoangthongnguyen06.github.io/hushbid/) does both in one click.\n")
	return sb.String()
}

// writeCards lays relics out three per row.
func writeCards(sb *strings.Builder, ids []string) {
	for row := 0; row < len(ids); row += 3 {
		sb.WriteString("<gno-columns>\n")
		for j := row; j < row+3; j++ {
			if j > row {
				sb.WriteString("<gno-columns-sep />\n")
			}
			if j >= len(ids) {
				sb.WriteString("&nbsp;\n")
				continue
			}
			id := ids[j]
			sb.WriteString(ufmt.Sprintf("[![%s](%s)](%s:relic/%s)\n\n", plainName(id), ArtDataURI(id), selfPath, id))
			sb.WriteString(ufmt.Sprintf("**#%s %s**  \n%s · %s\n", id, plainName(id), Rarity(id), holder(id)))
		}
		sb.WriteString("</gno-columns>\n\n")
	}
}

func renderRelic(id string) string {
	if !exists(id) {
		return "# Not found yet\n\n[Back to the relics](" + selfPath + ")"
	}
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# #%s %s\n\n", id, Name(id)))
	sb.WriteString(ufmt.Sprintf("![%s](%s)\n\n", plainName(id), ArtDataURI(id)))
	sb.WriteString(ufmt.Sprintf("- Rarity: **%s**\n- Holder: %s\n\n", Rarity(id), holder(id)))
	sb.WriteString("[← All relics](" + selfPath + ")")
	return sb.String()
}

func holder(id string) string {
	owner, err := Token.OwnerOf(grc721.TokenID(id))
	if err != nil {
		return "—"
	}
	if owner == house.Address() {
		return "🔨 at auction"
	}
	s := owner.String()
	return s[:8] + "…" + s[len(s)-4:]
}

func relicJSON(id string) string {
	if !exists(id) {
		return "null"
	}
	owner, _ := Token.OwnerOf(grc721.TokenID(id))
	return ufmt.Sprintf(`{"id":%s,"name":%s,"rarity":%s,"owner":%s,"atAuction":%t}`,
		strconv.Quote(id), strconv.Quote(plainName(id)), strconv.Quote(rarityName(id)),
		strconv.Quote(owner.String()), owner == house.Address())
}

func ownerJSON(owner address) string {
	var sb strings.Builder
	sb.WriteString(`{"owner":` + strconv.Quote(owner.String()) + `,"relics":[`)
	for i, id := range holdings.tokensOf(owner) {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(ufmt.Sprintf(`{"id":%s,"name":%s,"rarity":%s}`,
			strconv.Quote(id), strconv.Quote(plainName(id)), strconv.Quote(rarityName(id))))
	}
	n := 0
	if v := mintedBy.Get(owner.String()); v != nil {
		n = v.(int)
	}
	sb.WriteString(ufmt.Sprintf(`],"mintsLeft":%d,"collection":%s,"house":%s}`,
		MaxPerAddress-n, strconv.Quote(CollectionKey), strconv.Quote(house.Address().String())))
	return sb.String()
}

func exists(id string) bool {
	_, err := Token.OwnerOf(grc721.TokenID(id))
	return err == nil
}

func padID(id string) string {
	for len(id) < 6 {
		id = "0" + id
	}
	return id
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
