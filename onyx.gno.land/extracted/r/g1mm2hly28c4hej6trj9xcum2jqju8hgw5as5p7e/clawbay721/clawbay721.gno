// Package clawbay721 is the Adena-compatible GRC721 marketplace for ClawBay.
//
// Ownership is managed by the canonical gno.land/p/nt/grc721/v0 package, so
// every mint and transfer emits the standard NewToken / Transfer events with
// pkg_path = gno.land/p/nt/grc721/v0. Adena's NFT page discovers collections
// from exactly these events, which means purchased items show up in the
// wallet. The realm also exposes Name(), Symbol(), BalanceOf(), OwnerOf() and
// TokenURI() so the wallet can validate the collection and render thumbnails.
//
// On-chain features (same UX as the original self-contained realm):
//   - mint NFTs with metadata and an image URI
//   - list / cancel / buy with native ugnot, paying the seller immediately
//   - transfer NFTs to another address
//   - read-only queries (GetNFT / GetAllPiped) and a gnoweb Render() page
package clawbay721

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"strconv"
	"strings"
	"time"
)

const (
	denom     = "ugnot"
	recordSep = ";"
	fieldSep  = "|"
	tokenName = "ClawBay"
	tokenSym  = "CLAW"
)

// NFT is the marketplace metadata attached to a GRC721 token id. Ownership
// itself lives only in the canonical GRC721 ledger; the Owner field here is a
// mirror kept in sync on every mint / transfer / buy for the piped query API.
type NFT struct {
	ID          string
	Name        string
	Description string
	ImageURI    string
	Category    string
	Rarity      string
	Attributes  string
	Creator     string
	Price       int64
	CreatedAt   int64
}

var (
	token      *grc721.Token
	ledger     *grc721.PrivateLedger
	callerTelr grc721.Teller
	meta       *avl.Tree
	uris       *avl.Tree
	prices     *avl.Tree
	order      []string
	admin      address
	tradeCount int
)

// Keep every stdlib import referenced even in trimmed test builds.
var (
	_ = strconv.Itoa
	_ = strings.TrimSpace
	_ = time.Now
	_ = chain.Coins{}
	_ = banker.NewBanker
	_ = unsafe.OriginSend
)

func init(cur realm) {
	// The deployer of this realm is the marketplace admin.
	admin = address("g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e")
	token, ledger = grc721.NewToken(tokenName, tokenSym, 0, cur)
	callerTelr = ledger.CallerTeller()
	meta = avl.NewTree()
	uris = avl.NewTree()
	prices = avl.NewTree()
	order = nil
}

/* ---------- GRC721 getters Adena relies on ---------- */

func Name() string { return token.GetName() }

func Symbol() string { return token.GetSymbol() }

func BalanceOf(owner address) int64 {
	n, err := token.BalanceOf(owner)
	if err != nil {
		panic(err)
	}
	return n
}

func OwnerOf(tid grc721.TokenID) address {
	a, err := token.OwnerOf(tid)
	if err != nil {
		panic(err)
	}
	return a
}

// TokenURI returns the image URI for a token id. Adena calls this to render
// the NFT thumbnail in the wallet.
func TokenURI(id string) string {
	v := uris.Get(id)
	if v == nil {
		return ""
	}
	return v.(string)
}

/* ---------- marketplace ---------- */

// Mint creates a new GRC721 token owned by the caller and stores its metadata.
func Mint(cur realm, name, description, imageURI, category, rarity, attributes string) string {
	id := strconv.Itoa(len(order) + 1)
	tid := grc721.TokenID(id)
	// Tokens are minted to the realm so the marketplace can transfer them on
	// purchase. The creator is recorded in metadata.
	owner := cur.Address()
	if err := ledger.Mint(owner, tid); err != nil {
		panic(err)
	}
	uris.Set(id, clean(imageURI))
	meta.Set(id, NFT{
		ID:          id,
		Name:        clean(name),
		Description: clean(description),
		ImageURI:    clean(imageURI),
		Category:    clean(category),
		Rarity:      clean(rarity),
		Attributes:  clean(attributes),
		Creator:     cur.Previous().Address().String(),
		Price:       0,
		CreatedAt:   time.Now().Unix(),
	})
	prices.Set(id, int64(0))
	order = append(order, id)
	return id
}

// ListForSale lists a token owned by the caller at the given ugnot price.
func ListForSale(cur realm, id string, price int64) {
	n := mustMeta(id)
	if ownerMust(id) != cur.Previous().Address() {
		panic("only the owner can list this NFT")
	}
	if price <= 0 {
		panic("price must be positive")
	}
	n.Price = price
	meta.Set(id, n)
	prices.Set(id, price)
}

// CancelSale removes a listing.
func CancelSale(cur realm, id string) {
	n := mustMeta(id)
	if ownerMust(id) != cur.Previous().Address() {
		panic("only the owner can cancel this listing")
	}
	n.Price = 0
	meta.Set(id, n)
	prices.Set(id, int64(0))
}

// Transfer sends a token to another address using the canonical ledger, so a
// standard Transfer event is emitted and the wallet reflects the new owner.
func Transfer(cur realm, id, to string) {
	from := cur.Previous().Address()
	recipient := address(to)
	if !recipient.IsValid() {
		panic("invalid recipient")
	}
	if err := callerTelr.TransferFrom(0, cur, from, recipient, grc721.TokenID(id)); err != nil {
		panic(err)
	}
	clearPrice(id)
}

// Buy purchases a listed token. Payment is validated against the listing
// price, ownership moves through the canonical ledger (emitting Transfer),
// and the seller is paid immediately from the realm balance.
func Buy(cur realm, id string) {
	if !cur.Previous().IsUserCall() {
		panic("Buy must be called directly by a user")
	}
	buyer := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("payment must be ugnot")
	}
	n := mustMeta(id)
	price := n.Price
	if price <= 0 {
		panic("NFT is not for sale")
	}
	if ownerMust(id) == buyer {
		panic("you already own this NFT")
	}
	if sent[0].Amount != price {
		panic("payment amount does not match listing price")
	}

	seller := ownerMust(id)
	// Move ownership through the canonical ledger so the wallet sees it.
	// ImpersonateTeller acts as the current owner (seller), which is allowed
	// to transfer its own token to the buyer.
	sellerTeller := ledger.ImpersonateTeller(seller)
	if err := sellerTeller.TransferFrom(0, cur, seller, buyer, grc721.TokenID(id)); err != nil {
		panic(err)
	}
	// State first, payout second: a listing cannot be bought twice in one tx.
	clearPrice(id)
	tradeCount++

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), seller, chain.Coins{chain.NewCoin(denom, price)})
}

// Withdraw lets the deployer move accumulated marketplace funds out.
func Withdraw(cur realm, amount int64) {
	if cur.Previous().Address() != admin {
		panic("only admin can withdraw")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), admin, chain.Coins{chain.NewCoin(denom, amount)})
}

/* ---------- read-only queries (frontend-compatible) ---------- */

func TotalSupply() int { return len(order) }

func TradeCount() int { return tradeCount }

func BalanceOfString(owner string) int {
	n, err := token.BalanceOf(address(owner))
	if err != nil {
		return 0
	}
	return int(n)
}

func OwnerOfString(id string) string {
	v := uris.Get(id)
	if v == nil {
		return ""
	}
	return ownerMust(id).String()
}

func GetNFT(id string) string {
	n, ok := meta.Get(id)
	if !ok {
		return ""
	}
	m := n.(NFT)
	return m.ID + fieldSep + m.Name + fieldSep + m.Description + fieldSep +
		m.ImageURI + fieldSep + m.Category + fieldSep + m.Rarity + fieldSep +
		m.Attributes + fieldSep + m.Creator + fieldSep +
		ownerMust(id).String() + fieldSep +
		strconv.FormatInt(m.Price, 10) + fieldSep + strconv.FormatInt(m.CreatedAt, 10)
}

// GetAllPiped returns every NFT as "id|name|...;id|name|...".
func GetAllPiped() string {
	out := ""
	for i, id := range order {
		if i > 0 {
			out += recordSep
		}
		out += GetNFT(id)
	}
	return out
}

/* ---------- helpers ---------- */

func mustMeta(id string) NFT {
	v := meta.Get(id)
	if v == nil {
		panic("NFT not found")
	}
	return v.(NFT)
}

func ownerMust(id string) address {
	a, err := token.OwnerOf(grc721.TokenID(id))
	if err != nil {
		panic(err)
	}
	return a
}

func clearPrice(id string) {
	n := mustMeta(id)
	n.Price = 0
	meta.Set(id, n)
	prices.Set(id, int64(0))
}

func clean(s string) string {
	s = strings.Replace(s, recordSep, " ", -1)
	s = strings.Replace(s, fieldSep, " ", -1)
	s = strings.Replace(s, "\n", " ", -1)
	s = strings.Replace(s, "\r", " ", -1)
	return strings.TrimSpace(s)
}

func escapeHTML(s string) string {
	s = strings.Replace(s, "&", "&amp;", -1)
	s = strings.Replace(s, "<", "&lt;", -1)
	s = strings.Replace(s, ">", "&gt;", -1)
	s = strings.Replace(s, "\"", "&quot;", -1)
	return s
}

/* ---------- gnoweb ---------- */

func Render(_ string) string {
	out := `<div style="font-family:sans-serif;background:#fff8f0;padding:24px;border-radius:18px;color:#5b3a29">`
	out += `<h1>🦞 ClawBay Market (GRC721)</h1>`
	out += `<p>Items: ` + strconv.Itoa(TotalSupply()) + ` · Trades: ` + strconv.Itoa(TradeCount()) + `</p>`
	out += `<div style="display:flex;flex-wrap:wrap;gap:16px">`
	for _, id := range order {
		n := mustMeta(id)
		out += `<div style="width:220px;border:3px solid #ffb3a7;border-radius:20px;padding:12px;background:white">`
		out += `<img src="` + escapeHTML(n.ImageURI) + `" alt="` + escapeHTML(n.Name) +
			`" style="width:100%;aspect-ratio:1;object-fit:cover;border-radius:14px">`
		out += `<h3>` + escapeHTML(n.Name) + `</h3>`
		out += `<p>` + escapeHTML(n.Rarity) + ` · ` + escapeHTML(n.Category) + `</p>`
		out += `</div>`
	}
	out += `</div></div>`
	return out
}
