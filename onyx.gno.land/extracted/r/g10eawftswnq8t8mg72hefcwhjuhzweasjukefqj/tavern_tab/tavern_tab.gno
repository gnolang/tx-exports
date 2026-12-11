// Package tavern_tab is Rounds & Regulars — The Tavern Tab.
//
// An on-chain tavern tab economy on Gno.land testnet (chain onyx-1).
// Open a tab with real test-GNOT, order drinks, buy a round for the
// whole table, fill the communal Cheer meter to trigger Happy Hour, and
// earn Regular status. Built for the Gnome Tavern Hackathon (DoraHacks,
// submissions close 18 Dec 2026 01:00 UTC).
//
// Flow:
//  1. OpenTab() — free, opens your tab.
//  2. TopUp() — deposit ugnot into your tab (-send, min 50,000ugnot).
//  3. Order(drink) — pay from your tab, get a drink, +1 Cheer.
//  4. BuyRound(drink, toast) — pay for one drink for EVERY open tab at
//     the table (needs at least one other open tab). Each gnome served
//     earns you +1 Round point; your toast goes on the board.
//  5. Cheer hits 10 → Happy Hour: all drinks half price for 50 blocks.
//  6. Buy 3+ rounds → Regular: 10% off your own orders, forever.
//  7. SettleTab() — close your tab, withdraw the remaining balance.
//  8. TipBarkeep() — tip the keeper (-send, min 1,000ugnot).
//
// Safety: coin-moving functions accept direct user calls only
// (cur.Previous().IsUserCall()) and read the sent amount from
// unsafe.OriginSend(), so a payment can never be faked through an
// intermediate realm (the pattern from Gno's official atomicswap
// example). Payouts use banker.BankerTypeRealmSend, which can only
// spend this realm's own coins. Accounting invariant: realm coins =
// sum of tab balances + earnings.
package tavern_tab

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	// Drinks (IDs 1-4).
	DrinkAle     = 1
	DrinkMead    = 2
	DrinkStout   = 3
	DrinkReserve = 4

	// Menu prices in ugnot (1 GNOT = 1,000,000 ugnot).
	priceAle     int64 = 100000  // 0.1 GNOT
	priceMead    int64 = 250000  // 0.25 GNOT
	priceStout   int64 = 400000  // 0.4 GNOT
	priceReserve int64 = 1000000 // 1.0 GNOT

	minTopUp       int64 = 50000 // 0.05 GNOT
	minTip         int64 = 1000  // 0.001 GNOT
	cheerTarget          = 10    // cheer needed to trigger Happy Hour
	happyHourLen   int64 = 50    // Happy Hour lasts 50 blocks
	regularRounds        = 3     // rounds bought to become a Regular
	maxTabs              = 200   // most open tabs at once
	maxToastLen          = 140   // chars per toast
	maxToasts            = 20    // toasts kept on the board
)

// Tab is one gnome's open tab at the tavern.
type Tab struct {
	Owner   address
	Balance int64 // ugnot held by the realm for this tab
	Drinks  int   // drinks received (ordered + served in rounds)
	Rounds  int   // rounds bought by this gnome
	Regular bool  // 10% off own orders once Rounds >= regularRounds
}

// Toast is a message attached to a bought round.
type Toast struct {
	By   address
	Text string
}

var (
	// creator is the barkeep: the deployer, whose address is part of
	// the realm path. Hardcoded, NOT read from init(): on-chain e2e
	// (11 Dec 2026) showed unsafe.OriginCaller() inside init()
	// returning the block validator's address instead of the
	// deployer, which locked WithdrawEarnings for the real barkeep.
	creator address = address("g10eawftswnq8t8mg72hefcwhjuhzweasjukefqj")
	tabs    avl.Tree // owner address string -> *Tab
	players []address
	toasts       []Toast
	cheer        int   // 0..cheerTarget-1 while no Happy Hour
	happyUntil   int64 // block height Happy Hour ends (0 = never started)
	drinksServed int
	roundsBought int
	tipsTotal    int64
	earnings     int64 // drink payments + tips, withdrawable by creator
)

// require panics with msg unless check holds.
func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// requireUser panics unless the call came directly from a user
// (gnokey maketx call), not through another realm.
func requireUser(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
}

// sendCoins pays amount ugnot from this realm to `to`.
func sendCoins(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// drinkPrice returns the menu price of a drink, or panics on unknown ID.
func drinkPrice(drink int) int64 {
	switch drink {
	case DrinkAle:
		return priceAle
	case DrinkMead:
		return priceMead
	case DrinkStout:
		return priceStout
	case DrinkReserve:
		return priceReserve
	default:
		panic("unknown drink")
	}
}

// DrinkPrice returns the menu price of a drink in ugnot.
func DrinkPrice(_ realm, drink int) int64 {
	return drinkPrice(drink)
}

// DrinkName returns the menu name of a drink.
func DrinkName(_ realm, drink int) string {
	switch drink {
	case DrinkAle:
		return "Ale"
	case DrinkMead:
		return "Mead"
	case DrinkStout:
		return "Stout"
	case DrinkReserve:
		return "Reserve"
	default:
		panic("unknown drink")
	}
}

// isHappyHour reports whether Happy Hour is active right now.
func isHappyHour() bool {
	return happyUntil > 0 && runtime.ChainHeight() < happyUntil
}

// IsHappyHour reports whether Happy Hour is active right now.
func IsHappyHour(_ realm) bool {
	return isHappyHour()
}

// addCheer adds n cheer. At cheerTarget it triggers Happy Hour for
// happyHourLen blocks and resets. Drinks served during Happy Hour do
// not build the next one.
func addCheer(n int) {
	if isHappyHour() {
		return
	}
	cheer += n
	if cheer >= cheerTarget {
		cheer = 0
		happyUntil = runtime.ChainHeight() + happyHourLen
	}
}

// priceFor returns what `tab` pays for one drink right now: half price
// during Happy Hour, then 10% off for Regulars. Both stack.
func priceFor(drink int, tab *Tab) int64 {
	p := drinkPrice(drink)
	if isHappyHour() {
		p = p / 2
	}
	if tab.Regular {
		p = p * 9 / 10
	}
	return p
}

// getTab returns the caller's tab or nil.
func getTab(player address) *Tab {
	v := tabs.Get(player.String())
	if v == nil {
		return nil
	}
	return v.(*Tab)
}

// mustTab returns the player's tab or panics if they have none open.
func mustTab(player address) *Tab {
	tab := getTab(player)
	if tab == nil {
		panic("no open tab — call OpenTab first")
	}
	return tab
}

// removePlayer drops addr from the players list (keeps order).
func removePlayer(addr address) {
	for i, p := range players {
		if p == addr {
			players = append(players[:i], players[i+1:]...)
			return
		}
	}
}

// OpenTab opens a tab for the caller. Free; one tab per gnome.
func OpenTab(cur realm) {
	requireUser(cur)
	caller := cur.Previous().Address()
	require(getTab(caller) == nil, "tab already open")
	require(tabs.Size() < maxTabs, "tavern is full")
	tabs.Set(caller.String(), &Tab{Owner: caller})
	players = append(players, caller)
}

// TopUp deposits the ugnot sent with this call into the caller's tab.
// Minimum 50,000ugnot. Call with -send <n>ugnot.
func TopUp(cur realm) {
	requireUser(cur)
	tab := mustTab(cur.Previous().Address())
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot", "send ugnot only")
	require(sent[0].Amount >= minTopUp, "minimum top-up is 50000ugnot")
	tab.Balance += sent[0].Amount
}

// Order buys one drink from the caller's tab and serves it.
// Returns the price paid in ugnot.
func Order(cur realm, drink int) int64 {
	requireUser(cur)
	tab := mustTab(cur.Previous().Address())
	price := priceFor(drink, tab)
	require(tab.Balance >= price, "insufficient tab balance — top up first")
	tab.Balance -= price
	tab.Drinks++
	drinksServed++
	earnings += price
	addCheer(1)
	return price
}

// BuyRound buys one drink for EVERY open tab at the table — including
// the buyer's — at full menu price, and attaches a toast to the board.
// The buyer earns +1 Round point per gnome served. Needs at least one
// other open tab. Returns the total cost in ugnot.
func BuyRound(cur realm, drink int, toast string) int64 {
	requireUser(cur)
	buyer := mustTab(cur.Previous().Address())
	require(len(players) >= 2, "no one else at the table — wait for another tab")
	require(len(toast) <= maxToastLen, "toast too long (max 140 chars)")
	unit := drinkPrice(drink)
	cost := unit * int64(len(players))
	require(buyer.Balance >= cost, "insufficient tab balance for a round")
	buyer.Balance -= cost
	earnings += cost
	for _, p := range players {
		t := mustTab(p)
		t.Drinks++
		drinksServed++
	}
	buyer.Rounds += len(players)
	if buyer.Rounds >= regularRounds {
		buyer.Regular = true
	}
	roundsBought++
	addCheer(len(players))
	if toast != "" {
		toasts = append(toasts, Toast{By: cur.Previous().Address(), Text: toast})
		if len(toasts) > maxToasts {
			toasts = toasts[1:]
		}
	}
	return cost
}

// SettleTab closes the caller's tab and refunds the remaining balance
// exactly. Returns the refunded amount in ugnot.
func SettleTab(cur realm) int64 {
	requireUser(cur)
	caller := cur.Previous().Address()
	tab := mustTab(caller)
	amount := tab.Balance
	if amount > 0 {
		sendCoins(cur, caller, amount)
	}
	tabs.Remove(caller.String())
	removePlayer(caller)
	return amount
}

// TipBarkeep tips the keeper with the ugnot sent with this call.
// Minimum 1,000ugnot. Call with -send <n>ugnot.
func TipBarkeep(cur realm) {
	requireUser(cur)
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot", "send ugnot only")
	require(sent[0].Amount >= minTip, "minimum tip is 1000ugnot")
	tipsTotal += sent[0].Amount
	earnings += sent[0].Amount
}

// WithdrawEarnings pays the realm's earnings (drink payments + tips)
// to the barkeep (creator). Only the creator can call it. Returns the
// amount withdrawn in ugnot.
func WithdrawEarnings(cur realm) int64 {
	requireUser(cur)
	require(cur.Previous().Address() == creator, "only the barkeep can withdraw earnings")
	amount := earnings
	if amount > 0 {
		sendCoins(cur, creator, amount)
		earnings = 0
	}
	return amount
}

// Creator returns the barkeep's address.
func Creator(_ realm) address {
	return creator
}

// GetTab returns a player's tab: balance (ugnot), drinks received,
// rounds bought, and Regular status. Zeros when no tab is open.
func GetTab(_ realm, player address) (int64, int, int, bool) {
	tab := getTab(player)
	if tab == nil {
		return 0, 0, 0, false
	}
	return tab.Balance, tab.Drinks, tab.Rounds, tab.Regular
}

// GetCheer returns the Cheer meter (0..9), the block height Happy Hour
// ends at (0 if never started), and whether Happy Hour is active.
func GetCheer(_ realm) (int, int64, bool) {
	return cheer, happyUntil, isHappyHour()
}

// GetStats returns open tabs, drinks served, rounds bought, total tips
// (ugnot), and current earnings (ugnot).
func GetStats(_ realm) (int, int, int, int64, int64) {
	return tabs.Size(), drinksServed, roundsBought, tipsTotal, earnings
}

// Toasts returns the toasts on the board, newest last, as
// "text (by g1...)".
func Toasts(_ realm) []string {
	out := make([]string, len(toasts))
	for i, t := range toasts {
		out[i] = t.Text + " (by " + t.By.String() + ")"
	}
	return out
}

// topN returns the top n players by score, as "address: score" lines.
func topN(n int, score func(*Tab) int) []string {
	// Collect candidates.
	cands := make([]*Tab, 0, len(players))
	for _, p := range players {
		cands = append(cands, mustTab(p))
	}
	out := make([]string, 0, n)
	for len(out) < n && len(cands) > 0 {
		best := 0
		for i := 1; i < len(cands); i++ {
			if score(cands[i]) > score(cands[best]) {
				best = i
			}
		}
		if score(cands[best]) <= 0 {
			break
		}
		out = append(out, cands[best].Owner.String()+": "+strconv.Itoa(score(cands[best])))
		cands = append(cands[:best], cands[best+1:]...)
	}
	return out
}

// TopRegulars returns the top 5 gnomes by rounds bought.
func TopRegulars(_ realm) []string {
	return topN(5, func(t *Tab) int { return t.Rounds })
}

// TopDrinkers returns the top 5 gnomes by drinks received.
func TopDrinkers(_ realm) []string {
	return topN(5, func(t *Tab) int { return t.Drinks })
}
