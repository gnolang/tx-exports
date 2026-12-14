// Gnome's Brewmaster — a single-player tavern management game that lives
// entirely inside a Gno.land realm.
//
// You are the new brewmaster of a gnome tavern. Buy ingredients from the
// tavern shop with testnet GNOT, brew drinks that mature over block height,
// serve the orders your NPC guests ask for, collect tips from the tavern
// till, and climb the Brewmaster leaderboard. Every step is a realm
// transaction: inventory, cellar, reputation and the leaderboard are all
// on-chain state, there is no game server.
//
// How to play (gnoweb Actions tab or any Gno wallet):
//  1. BuyIngredient("hops", 2)     — send the exact ugnot price shown below.
//  2. StartBrew("ale")             — consumes ingredients, starts maturing.
//  3. Wait for the brew to mature (block height), then check your order.
//  4. ServeOrder()                 — if a mature brew matches the guest's
//     order you earn reputation and a tip paid from the till.
//  5. Repeat, try rarer recipes, and watch the leaderboard in Render.
//
// The guest order is deterministic: it is derived from your address and how
// many guests you have served, so it never changes behind your back and
// anyone can verify it. Tips are capped below ingredient cost so the till
// (funded by ingredient sales) can never be drained by serving.
package brewmaster

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// ---------------------------------------------------------------------------
// Catalogue
// ---------------------------------------------------------------------------

// Ingredient is one item sold by the tavern shop.
type Ingredient struct {
	Name  string
	Emoji string
	Price int64 // ugnot per unit
}

var ingredients = []Ingredient{
	{Name: "hops", Emoji: "🌿", Price: 1000},
	{Name: "barley", Emoji: "🌾", Price: 800},
	{Name: "honey", Emoji: "🍯", Price: 1500},
	{Name: "mushroom", Emoji: "🍄", Price: 2000},
}

// Recipe turns ingredients into a drink after MatureBlocks blocks.
type Recipe struct {
	Name         string
	Emoji        string
	Needs        map[string]int64
	MatureBlocks int64
	Tip          int64 // ugnot paid from the till on a matching serve
	Rep          int64 // reputation earned on a matching serve
}

var recipes = []Recipe{
	{
		Name: "ale", Emoji: "🍺",
		Needs:        map[string]int64{"hops": 1, "barley": 1},
		MatureBlocks: 2, Tip: 1200, Rep: 1,
	},
	{
		Name: "mead", Emoji: "🍯",
		Needs:        map[string]int64{"honey": 2, "barley": 1},
		MatureBlocks: 6, Tip: 2600, Rep: 3,
	},
	{
		Name: "stout", Emoji: "🍄",
		Needs:        map[string]int64{"mushroom": 2, "hops": 1, "barley": 1},
		MatureBlocks: 15, Tip: 4200, Rep: 6,
	},
}

// Guests who visit the tavern, in rotation.
var guests = []string{
	"Bram the Miner", "Old Tilda", "Pip the Bard", "Sister Fern",
	"Grub the Smith", "Wren the Scout", "Mother Moss", "Dain the Trader",
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Brew is one drink maturing (or ready) in a player's cellar.
type Brew struct {
	Recipe  string
	ReadyAt int64 // block height at which the brew matures
}

// Player is the full tavern record of one brewmaster.
type Player struct {
	Addr       address
	Inventory  map[string]int64
	Cellar     []Brew
	Reputation int64
	Served     int64
	Earned     int64 // total tips received, ugnot
	Spent      int64 // total ingredient spend, ugnot
}

var (
	players  = map[address]*Player{}
	joined   []address // join order, for stable leaderboard ties
	totalSrv int64
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func ingredientByName(name string) *Ingredient {
	for i := range ingredients {
		if ingredients[i].Name == name {
			return &ingredients[i]
		}
	}
	return nil
}

func recipeByName(name string) *Recipe {
	for i := range recipes {
		if recipes[i].Name == name {
			return &recipes[i]
		}
	}
	return nil
}

func playerOrCreate(addr address) *Player {
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr, Inventory: map[string]int64{}}
		players[addr] = p
		joined = append(joined, addr)
	}
	return p
}

// orderFor returns the deterministic guest + drink a player must serve next.
func orderFor(p *Player) (guest string, recipe *Recipe) {
	seed := int64(0)
	for _, c := range string(p.Addr) {
		seed = seed*31 + int64(c)
	}
	seed += p.Served * 7919
	if seed < 0 {
		seed = -seed
	}
	guest = guests[seed%int64(len(guests))]
	recipe = &recipes[(seed/int64(len(guests)))%int64(len(recipes))]
	return guest, recipe
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// ---------------------------------------------------------------------------
// Crossing functions (game actions)
// ---------------------------------------------------------------------------

// BuyIngredient buys qty units of an ingredient from the tavern shop.
// Send exactly price*qty ugnot with the call; the coins fund the till that
// later pays serving tips.
func BuyIngredient(cur realm, name string, qty int64) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can buy ingredients")
	}
	ing := ingredientByName(name)
	if ing == nil {
		panic("unknown ingredient: " + name)
	}
	if qty <= 0 || qty > 100 {
		panic("qty must be between 1 and 100")
	}
	cost := ing.Price * qty
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent != cost {
		panic("send exactly " + strconv.FormatInt(cost, 10) + "ugnot for " +
			strconv.FormatInt(qty, 10) + "x " + name)
	}
	p := playerOrCreate(cur.Previous().Address())
	p.Inventory[name] += qty
	p.Spent += cost
	return "Bought " + strconv.FormatInt(qty, 10) + "x " + ing.Emoji + " " + name +
		" for " + strconv.FormatInt(cost, 10) + "ugnot."
}

// StartBrew consumes a recipe's ingredients and puts a brew in your cellar.
// It matures after the recipe's MatureBlocks blocks.
func StartBrew(cur realm, recipeName string) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can brew")
	}
	r := recipeByName(recipeName)
	if r == nil {
		panic("unknown recipe: " + recipeName)
	}
	p := playerOrCreate(cur.Previous().Address())
	for name, need := range r.Needs {
		if p.Inventory[name] < need {
			panic("not enough " + name + ": need " + strconv.FormatInt(need, 10) +
				", have " + strconv.FormatInt(p.Inventory[name], 10))
		}
	}
	for name, need := range r.Needs {
		p.Inventory[name] -= need
	}
	readyAt := runtime.ChainHeight() + r.MatureBlocks
	p.Cellar = append(p.Cellar, Brew{Recipe: r.Name, ReadyAt: readyAt})
	return "Brewing " + r.Emoji + " " + r.Name + " — ready at block " +
		strconv.FormatInt(readyAt, 10) + " (now " +
		strconv.FormatInt(runtime.ChainHeight(), 10) + ")."
}

// ServeOrder serves your current guest if a mature brew in your cellar
// matches their order. You earn reputation and a tip from the till.
func ServeOrder(cur realm) string {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can serve")
	}
	p := playerOrCreate(cur.Previous().Address())
	guest, want := orderFor(p)
	height := runtime.ChainHeight()
	for i, b := range p.Cellar {
		if b.Recipe != want.Name {
			continue
		}
		if height < b.ReadyAt {
			panic(guest + " wants " + want.Emoji + " " + want.Name +
				" but it is still maturing until block " +
				strconv.FormatInt(b.ReadyAt, 10) + " (now " +
				strconv.FormatInt(height, 10) + ")")
		}
		// Remove the served brew from the cellar.
		p.Cellar = append(p.Cellar[:i], p.Cellar[i+1:]...)
		p.Served++
		totalSrv++
		p.Reputation += want.Rep
		p.Earned += want.Tip
		// Pay the tip from the till (realm balance, funded by shop sales).
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), p.Addr,
			chain.Coins{{Denom: "ugnot", Amount: want.Tip}})
		nextGuest, nextWant := orderFor(p)
		return guest + " loved the " + want.Emoji + " " + want.Name +
			"! +" + strconv.FormatInt(want.Rep, 10) + " reputation, tip " +
			strconv.FormatInt(want.Tip, 10) + "ugnot. Next guest: " +
			nextGuest + " wants " + nextWant.Emoji + " " + nextWant.Name + "."
	}
	panic(guest + " wants " + want.Emoji + " " + want.Name +
		" — no mature brew in your cellar. Brew one first!")
}

// ---------------------------------------------------------------------------
// Read-only views
// ---------------------------------------------------------------------------

// MyOrder returns the guest and drink a player must serve next.
func MyOrder(addr address) string {
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr, Inventory: map[string]int64{}}
	}
	guest, want := orderFor(p)
	return guest + " wants " + want.Emoji + " " + want.Name
}

// MyTavern returns a one-line summary of a player's tavern.
func MyTavern(addr address) string {
	p, ok := players[addr]
	if !ok {
		return "No tavern yet — buy an ingredient to open yours!"
	}
	return "Reputation " + strconv.FormatInt(p.Reputation, 10) +
		" · served " + strconv.FormatInt(p.Served, 10) +
		" · earned " + strconv.FormatInt(p.Earned, 10) + "ugnot" +
		" · cellar " + strconv.Itoa(len(p.Cellar)) + " brew(s)"
}

func leaderboard() []*Player {
	board := make([]*Player, 0, len(joined))
	for _, addr := range joined {
		board = append(board, players[addr])
	}
	// Insertion sort: reputation desc, then earned desc. Join order breaks
	// remaining ties (stable), and the board is small.
	for i := 1; i < len(board); i++ {
		for j := i; j > 0; j-- {
			a, b := board[j-1], board[j]
			if a.Reputation > b.Reputation ||
				(a.Reputation == b.Reputation && a.Earned >= b.Earned) {
				break
			}
			board[j-1], board[j] = b, a
		}
	}
	return board
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// Render draws the tavern: shop, recipes, how to play, and the leaderboard.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🍺 Gnome's Brewmaster\n\n")
	b.WriteString("Run a gnome tavern that lives entirely on-chain. Buy ingredients, " +
		"brew drinks that mature over block height, serve your guests, collect " +
		"tips, and climb the leaderboard. Current block: **" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "** · guests served so far: **" +
		strconv.FormatInt(totalSrv, 10) + "**\n\n")

	b.WriteString("## 🛒 Tavern shop — `BuyIngredient(name, qty)`\n\n")
	b.WriteString("Send the exact ugnot price with your call; sales fund the tip till.\n\n")
	b.WriteString("| Ingredient | Price (ugnot) |\n|---|---|\n")
	for _, ing := range ingredients {
		b.WriteString("| " + ing.Emoji + " " + ing.Name + " | " +
			strconv.FormatInt(ing.Price, 10) + " |\n")
	}

	b.WriteString("\n## 📖 Recipes — `StartBrew(recipe)`\n\n")
	b.WriteString("| Drink | Needs | Matures | Tip (ugnot) | Reputation |\n|---|---|---|---|---|\n")
	for _, r := range recipes {
		needs := []string{}
		for _, ing := range ingredients {
			if n, ok := r.Needs[ing.Name]; ok {
				needs = append(needs, strconv.FormatInt(n, 10)+"x "+ing.Emoji+" "+ing.Name)
			}
		}
		b.WriteString("| " + r.Emoji + " " + r.Name + " | " + strings.Join(needs, ", ") +
			" | " + strconv.FormatInt(r.MatureBlocks, 10) + " blocks | " +
			strconv.FormatInt(r.Tip, 10) + " | +" + strconv.FormatInt(r.Rep, 10) + " |\n")
	}

	b.WriteString("\n## 🎮 How to play\n\n")
	b.WriteString("1. `BuyIngredient(\"hops\", 1)` + `BuyIngredient(\"barley\", 1)` — send exact ugnot.\n")
	b.WriteString("2. `StartBrew(\"ale\")` — it matures after a few blocks.\n")
	b.WriteString("3. Check your guest with `MyOrder(yourAddress)` and your cellar with `MyTavern(yourAddress)`.\n")
	b.WriteString("4. `ServeOrder()` when a mature brew matches the order — earn reputation + tip.\n")
	b.WriteString("5. Rarer drinks (mead, stout) take longer but pay more. Top the leaderboard!\n\n")
	b.WriteString("Guest orders are deterministic (derived from your address + guests served), " +
		"so they are fair and verifiable. Tips are capped below ingredient cost, " +
		"so the till can never be drained by serving.\n")

	b.WriteString("\n## 🏆 Brewmaster leaderboard\n\n")
	board := leaderboard()
	if len(board) == 0 {
		b.WriteString("No brewmasters yet — be the first to open a tavern!\n")
	} else {
		b.WriteString("| # | Brewmaster | Reputation | Served | Earned (ugnot) |\n|---|---|---|---|---|\n")
		for i, p := range board {
			if i >= 20 {
				break
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortAddr(p.Addr) + "` | " +
				strconv.FormatInt(p.Reputation, 10) + " | " +
				strconv.FormatInt(p.Served, 10) + " | " +
				strconv.FormatInt(p.Earned, 10) + " |\n")
		}
	}
	return b.String()
}
