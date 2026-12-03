// Package onthehouse is "On The House": an on-chain tavern tab & rounds
// realm on Gno.land.
//
// Patrons register a name, open shared tabs, and order food and drink from
// a fixed menu, paying real ugnot that lands in the tavern till. Anyone can
// buy a round for the house, funding a public pool that other patrons can
// claim drinks from. A notice board and a regulars leaderboard are rendered
// straight from realm state.
//
// Tabs are pay-as-you-order: every order is paid in full when it is placed,
// so a tab total is always settled by construction. The even-split quote on
// each tab page (computed by the tabmath pure package) shows what an equal
// split of the same total would look like.
package onthehouse

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g18ruq54n3h3ph72dgj4dammhyqqktc96kxp7ywr/tabmath"
)

const denomUGNOT = "ugnot"

// roundMin is the smallest contribution that counts as buying a round.
const roundMin int64 = 5000

// claimCooldownBlocks is the minimum number of blocks between two
// on-the-house drink claims by the same patron.
const claimCooldownBlocks int64 = 100

// MenuItem is one line of the tavern menu. Prices are in ugnot.
type MenuItem struct {
	Name  string
	Price int64
}

var menu = []MenuItem{
	{"Honey Ale", 2000},
	{"Spiced Mead", 2500},
	{"Mushroom Pie", 3000},
	{"Berry Tart", 3500},
	{"Root Vegetable Stew", 5000},
	{"Tavern Feast Platter", 12000},
}

// Patron is a registered regular of the tavern.
type Patron struct {
	Name            string
	Spent           int64 // total ugnot spent on orders
	Rounds          int64 // rounds bought for the house
	Claims          int64 // drinks claimed on the house
	LastClaimHeight int64
	JoinedHeight    int64
}

// TabOrder is a single paid menu order recorded against a tab.
type TabOrder struct {
	Patron  address
	ItemIdx int
	Price   int64
	Height  int64
}

// Tab is a shared tavern tab. Orders on it are paid when placed.
type Tab struct {
	ID      int
	Title   string
	Owner   address
	Members []address
	Orders  []TabOrder
	Open    bool
}

// Post is one message on the tavern notice board.
type Post struct {
	Author     address
	AuthorName string
	Text       string
	Height     int64
}

var (
	patrons     = map[address]*Patron{}
	nameOwner   = map[string]address{}
	patronOrder []address // registration order, for stable rendering
	tabs        []*Tab
	board       []Post
	housePool   int64 // ugnot in the rounds pool (coins sit at the realm address)
	totalOrders int64
	totalRounds int64
)

// --- helpers ---------------------------------------------------------------

// callerOf returns the address that directly called the realm and requires
// the call to come straight from a user transaction, so cross-realm calls
// cannot spend or impersonate a patron.
func callerOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("onthehouse: direct user calls only")
	}
	return prev.Address()
}

// sentUGNOT returns how much ugnot the current call carried.
func sentUGNOT() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == denomUGNOT {
			total += c.Amount
		}
	}
	return total
}

func requirePatron(addr address) *Patron {
	p, ok := patrons[addr]
	if !ok {
		panic("onthehouse: register first with Register")
	}
	return p
}

func getTab(tabID int) *Tab {
	if tabID < 0 || tabID >= len(tabs) {
		panic("onthehouse: no such tab")
	}
	return tabs[tabID]
}

func isMember(t *Tab, addr address) bool {
	for _, m := range t.Members {
		if m == addr {
			return true
		}
	}
	return false
}

// refundExcess sends back any ugnot sent above price, so patrons only ever
// pay the exact menu price.
func refundExcess(cur realm, to address, sent, price int64) {
	if sent > price {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, sent-price)))
	}
}

// --- public functions --------------------------------------------------------

// Register makes the caller a regular of the tavern under a unique name.
func Register(cur realm, name string) string {
	caller := callerOf(cur)
	name = strings.TrimSpace(name)
	if len(name) < 3 || len(name) > 20 {
		panic("onthehouse: name must be 3-20 characters")
	}
	if _, taken := nameOwner[name]; taken {
		panic("onthehouse: that name is already taken")
	}
	if _, exists := patrons[caller]; exists {
		panic("onthehouse: this address is already registered")
	}
	patrons[caller] = &Patron{Name: name, JoinedHeight: runtime.ChainHeight()}
	nameOwner[name] = caller
	patronOrder = append(patronOrder, caller)
	return "Welcome to On The House, " + name + "."
}

// OpenTab opens a new shared tab owned by the caller and returns its ID.
func OpenTab(cur realm, title string) int {
	caller := callerOf(cur)
	requirePatron(caller)
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 60 {
		panic("onthehouse: tab title must be 1-60 characters")
	}
	id := len(tabs)
	tabs = append(tabs, &Tab{
		ID:      id,
		Title:   title,
		Owner:   caller,
		Members: []address{caller},
		Open:    true,
	})
	return id
}

// JoinTab adds the caller to an open tab.
func JoinTab(cur realm, tabID int) {
	caller := callerOf(cur)
	requirePatron(caller)
	t := getTab(tabID)
	if !t.Open {
		panic("onthehouse: that tab is closed")
	}
	if isMember(t, caller) {
		panic("onthehouse: already a member of this tab")
	}
	t.Members = append(t.Members, caller)
}

// CloseTab closes a tab. Only its owner can close it. All orders on the
// tab were paid when placed, so closing never leaves a debt.
func CloseTab(cur realm, tabID int) {
	caller := callerOf(cur)
	t := getTab(tabID)
	if t.Owner != caller {
		panic("onthehouse: only the tab owner can close it")
	}
	t.Open = false
}

// Order places a paid order on a tab the caller belongs to. The call must
// carry at least the menu price in ugnot; any excess is refunded.
func Order(cur realm, tabID int, itemIdx int) string {
	caller := callerOf(cur)
	p := requirePatron(caller)
	t := getTab(tabID)
	if !t.Open {
		panic("onthehouse: that tab is closed")
	}
	if !isMember(t, caller) {
		panic("onthehouse: join the tab before ordering")
	}
	if itemIdx < 0 || itemIdx >= len(menu) {
		panic("onthehouse: no such menu item")
	}
	item := menu[itemIdx]
	sent := sentUGNOT()
	if sent < item.Price {
		panic("onthehouse: send at least " + tabmath.FormatUGNOT(item.Price) + " with the order")
	}
	refundExcess(cur, caller, sent, item.Price)
	t.Orders = append(t.Orders, TabOrder{
		Patron:  caller,
		ItemIdx: itemIdx,
		Price:   item.Price,
		Height:  runtime.ChainHeight(),
	})
	p.Spent += item.Price
	totalOrders++
	return p.Name + " ordered " + item.Name + " on tab #" + strconv.Itoa(tabID) + "."
}

// BuyRound funds the public house pool with the ugnot carried by the call.
// Any amount at or above roundMin counts as one round.
func BuyRound(cur realm) string {
	caller := callerOf(cur)
	p := requirePatron(caller)
	sent := sentUGNOT()
	if sent < roundMin {
		panic("onthehouse: a round costs at least " + tabmath.FormatUGNOT(roundMin))
	}
	housePool += sent
	p.Rounds++
	totalRounds++
	return p.Name + " bought a round for the house (" + tabmath.FormatUGNOT(sent) + ")."
}

// ClaimDrink lets a patron take one menu item on the house, paid out of
// the rounds pool, subject to a per-patron cooldown.
func ClaimDrink(cur realm, itemIdx int) string {
	caller := callerOf(cur)
	p := requirePatron(caller)
	if itemIdx < 0 || itemIdx >= len(menu) {
		panic("onthehouse: no such menu item")
	}
	item := menu[itemIdx]
	h := runtime.ChainHeight()
	if p.LastClaimHeight != 0 && h-p.LastClaimHeight < claimCooldownBlocks {
		panic("onthehouse: on-the-house claims are cooling down for this patron")
	}
	if housePool < item.Price {
		panic("onthehouse: the house pool cannot cover that drink right now")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), denomUGNOT) < item.Price {
		panic("onthehouse: the tavern till is short; try again later")
	}
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denomUGNOT, item.Price)))
	housePool -= item.Price
	p.Claims++
	p.LastClaimHeight = h
	return "One " + item.Name + " on the house for " + p.Name + "."
}

// PostMessage leaves a message on the tavern notice board.
func PostMessage(cur realm, text string) {
	caller := callerOf(cur)
	p := requirePatron(caller)
	text = strings.TrimSpace(text)
	if len(text) == 0 || len(text) > 280 {
		panic("onthehouse: message must be 1-280 characters")
	}
	board = append(board, Post{
		Author:     caller,
		AuthorName: p.Name,
		Text:       text,
		Height:     runtime.ChainHeight(),
	})
}

// --- read-only views ---------------------------------------------------------

// TabTotal returns the sum of all orders placed on a tab, in ugnot.
func TabTotal(tabID int) int64 {
	t := getTab(tabID)
	amounts := make([]int64, len(t.Orders))
	for i, o := range t.Orders {
		amounts[i] = o.Price
	}
	return tabmath.Sum(amounts)
}

// PatronCount returns how many regulars are registered.
func PatronCount() int { return len(patronOrder) }

// HousePool returns the current rounds-pool balance in ugnot.
func HousePool() int64 { return housePool }
