// Package clawbay implements a cute NFT marketplace for the Lobster Empire
// game universe. It is intentionally self-contained: no external GRC721
// package is imported, so the realm can be deployed to any Gno.land network
// that only ships the core packages.
//
// On-chain features:
//   - mint NFTs (image URI + metadata) from any address
//   - list / cancel / buy with native ugnot
//   - transfer NFTs to another address
//   - read-only queries and a gnoweb Render() page
//
// Security notes:
//   - Buy only trusts unsafe.OriginSend() from a direct user call, so a
//     cross-realm call cannot spend the realm's pre-existing balance.
//   - Text fields are sanitized before storage to keep the pipe-delimited
//     query API and the Render() page unambiguous.
package clawbay

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom     = "ugnot"
	recordSep = ";"
	fieldSep  = "|"
)

// NFT is a marketplace item. Price is in ugnot; 0 means "not for sale".
type NFT struct {
	ID          string
	Name        string
	Description string
	ImageURI    string
	Category    string
	Rarity      string
	Attributes  string
	Creator     string
	Owner       string
	Price       int64
	CreatedAt   int64
}

var (
	nfts       []NFT
	admin      address
	tradeCount int
)

// init seeds a small curated Lobster Empire collection at deployment time.
func init(cur realm) {
	// The deployer of this realm is the marketplace admin.
	admin = address("g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e")
	seedGenesis()
}

func seedGenesis() {
	addGenesis(
		"帝国考古学家", "戴着探险帽的龙虾，刚刚挖出一块远古贝壳。",
		"https://nomadlab.site/market/assets/lobsters/L202.jpg",
		"lobster", "史诗", "职业:考古学家;力量:4;幸运:7", 1500000,
	)
	addGenesis(
		"摇滚钳手", "皮夹克、墨镜和两把电吉他，龙虾帝国的主舞台之王。",
		"https://nomadlab.site/market/assets/lobsters/L1.jpg",
		"lobster", "传说", "职业:摇滚乐手;力量:6;魅力:9", 2600000,
	)
	addGenesis(
		"深海骑士", "身披重甲的守卫，负责守护珊瑚城堡的大门。",
		"https://nomadlab.site/market/assets/lobsters/L203.jpg",
		"lobster", "稀有", "职业:骑士;防御:8;忠诚:10", 900000,
	)
	addGenesis(
		"泡泡魔法师", "会调制珍珠泡泡的年轻法师，攻击方式很可爱。",
		"https://nomadlab.site/market/assets/lobsters/L207.jpg",
		"lobster", "稀有", "职业:法师;魔力:8;可爱:10", 800000,
	)
	addGenesis(
		"钳子快递员", "龙虾帝国的物流担当，永远准时送达。",
		"https://nomadlab.site/market/assets/lobsters/L205.jpg",
		"game-item", "普通", "类型:道具;速度:6;耐久:3", 300000,
	)
	addGenesis(
		"珊瑚王冠", "只有帝国君主才能佩戴的珊瑚王冠。",
		"https://nomadlab.site/market/assets/lobsters/L208.jpg",
		"game-item", "传说", "类型:装备;防御:5;威望:10", 2200000,
	)
}

func addGenesis(name, description, imageURI, category, rarity, attributes string, price int64) {
	id := strconv.Itoa(len(nfts) + 1)
	nfts = append(nfts, NFT{
		ID:          id,
		Name:        clean(name),
		Description: clean(description),
		ImageURI:    clean(imageURI),
		Category:    clean(category),
		Rarity:      clean(rarity),
		Attributes:  clean(attributes),
		Creator:     "",
		Owner:       curAddress(),
		Price:       price,
		CreatedAt:   time.Now().Unix(),
	})
}

// curAddress returns the realm address during init; the curated collection is
// owned by the realm itself so that the first sale is a real on-chain trade.
func curAddress() string {
	return chain.PackageAddress("gno.land/r/g1mm2hly28c4hej6trj9xcum2jqju8hgw5as5p7e/clawbay").String()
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

func find(id string) int {
	for i := range nfts {
		if nfts[i].ID == id {
			return i
		}
	}
	return -1
}

func caller(cur realm) string {
	return cur.Previous().Address().String()
}

// Mint creates a new NFT owned by the caller.
func Mint(cur realm, name, description, imageURI, category, rarity, attributes string) string {
	if clean(name) == "" {
		panic("name is required")
	}
	if clean(imageURI) == "" {
		panic("imageURI is required")
	}
	id := strconv.Itoa(len(nfts) + 1)
	nfts = append(nfts, NFT{
		ID:          id,
		Name:        clean(name),
		Description: clean(description),
		ImageURI:    clean(imageURI),
		Category:    clean(category),
		Rarity:      clean(rarity),
		Attributes:  clean(attributes),
		Creator:     caller(cur),
		Owner:       caller(cur),
		Price:       0,
		CreatedAt:   time.Now().Unix(),
	})
	return id
}

// ListForSale puts an NFT on the market for price ugnot.
func ListForSale(cur realm, id string, price int64) {
	i := find(id)
	if i < 0 {
		panic("NFT not found")
	}
	if nfts[i].Owner != caller(cur) {
		panic("only the owner can list this NFT")
	}
	if price <= 0 {
		panic("price must be positive")
	}
	nfts[i].Price = price
}

// CancelSale removes an NFT from the market.
func CancelSale(cur realm, id string) {
	i := find(id)
	if i < 0 {
		panic("NFT not found")
	}
	if nfts[i].Owner != caller(cur) {
		panic("only the owner can cancel this listing")
	}
	nfts[i].Price = 0
}

// Transfer sends an NFT to another address, regardless of listing state.
func Transfer(cur realm, id, to string) {
	i := find(id)
	if i < 0 {
		panic("NFT not found")
	}
	if nfts[i].Owner != caller(cur) {
		panic("only the owner can transfer this NFT")
	}
	if clean(to) == "" {
		panic("recipient is required")
	}
	nfts[i].Owner = clean(to)
	nfts[i].Price = 0
}

// Buy purchases a listed NFT with the exact amount of ugnot attached to the
// call. The seller is paid immediately from the realm balance.
func Buy(cur realm, id string) {
	if !cur.Previous().IsUserCall() {
		panic("Buy must be called directly by a user")
	}
	buyer := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("payment must be ugnot")
	}

	i := find(id)
	if i < 0 {
		panic("NFT not found")
	}
	if nfts[i].Price <= 0 {
		panic("NFT is not for sale")
	}
	if nfts[i].Owner == buyer.String() {
		panic("you already own this NFT")
	}
	if sent[0].Amount != nfts[i].Price {
		panic("payment amount does not match listing price")
	}

	seller := address(nfts[i].Owner)
	amount := sent[0].Amount
	// State first, payout second: no listing can be bought twice in one tx.
	nfts[i].Owner = buyer.String()
	nfts[i].Price = 0
	tradeCount++

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), seller, chain.Coins{chain.NewCoin(denom, amount)})
}

// Withdraw lets the deployer move accumulated marketplace fees out of the
// realm. Trade volume is currently used only for the leaderboard.
func Withdraw(cur realm, amount int64) {
	if admin == (address("")) || cur.Previous().Address() != admin {
		panic("only the marketplace admin can withdraw")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), admin, chain.Coins{chain.NewCoin(denom, amount)})
}

// ---- read-only queries (usable with vm/qeval) ----

func TotalSupply() int { return len(nfts) }

func TradeCount() int { return tradeCount }

func OwnerOf(id string) string {
	i := find(id)
	if i < 0 {
		return ""
	}
	return nfts[i].Owner
}

func BalanceOf(owner string) int {
	count := 0
	for i := range nfts {
		if nfts[i].Owner == owner {
			count++
		}
	}
	return count
}

func GetNFT(id string) string {
	i := find(id)
	if i < 0 {
		return ""
	}
	return serialize(nfts[i])
}

// GetAllPiped returns every NFT as "id|name|...;id|name|...". Text is
// sanitized on write, so the delimiters are safe to parse in a frontend.
func GetAllPiped() string {
	out := ""
	for i := range nfts {
		if i > 0 {
			out += recordSep
		}
		out += serialize(nfts[i])
	}
	return out
}

func serialize(n NFT) string {
	return n.ID + fieldSep + n.Name + fieldSep + n.Description + fieldSep +
		n.ImageURI + fieldSep + n.Category + fieldSep + n.Rarity + fieldSep +
		n.Attributes + fieldSep + n.Creator + fieldSep + n.Owner + fieldSep +
		strconv.FormatInt(n.Price, 10) + fieldSep + strconv.FormatInt(n.CreatedAt, 10)
}

// Render powers the gnoweb page at https://<network>.testnets.gno.land/r/.../clawbay
func Render(_ string) string {
	out := `<div style="font-family:sans-serif;background:#fff8f0;padding:24px;border-radius:18px;color:#5b3a29">`
	out += `<h1>🦞 ClawBay Market</h1>`
	out += `<p>A cute NFT marketplace for the Lobster Empire game universe. ` +
		`Items: ` + strconv.Itoa(TotalSupply()) + ` · Trades: ` + strconv.Itoa(TradeCount()) + `</p>`
	out += `<div style="display:flex;flex-wrap:wrap;gap:16px">`
	for i := range nfts {
		n := nfts[i]
		out += `<div style="width:220px;border:3px solid #ffb3a7;border-radius:20px;padding:12px;background:white">`
		out += `<img src="` + escapeHTML(n.ImageURI) + `" alt="` + escapeHTML(n.Name) +
			`" style="width:100%;aspect-ratio:1;object-fit:cover;border-radius:14px">`
		out += `<h3>` + escapeHTML(n.Name) + `</h3>`
		out += `<p>` + escapeHTML(n.Rarity) + ` · ` + escapeHTML(n.Category) + `</p>`
		if n.Price > 0 {
			out += `<p><b>` + strconv.FormatInt(n.Price/1000000, 10) + ` GNOT</b></p>`
		} else {
			out += `<p>Not for sale</p>`
		}
		out += `<p style="font-size:12px;color:#8a6b5c">Owner: ` + escapeHTML(n.Owner) + `</p>`
		out += `</div>`
	}
	out += `</div></div>`
	return out
}
