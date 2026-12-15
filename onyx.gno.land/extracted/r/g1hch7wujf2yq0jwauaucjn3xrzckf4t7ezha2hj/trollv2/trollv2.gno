package trollv2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	templateID = "creatorcoin/v1"
	realmPath  = "gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/trollv2"
	supply     = int64(21000)
	decimals   = 0
	maxCoinName = 16
	minSymbol  = 2
	maxSymbol  = 6
	maxArt     = 4000
	maxArtLine = 80
	mintFee    = int64(11000000)
	poorFee    = int64(400000)
	poorCoins  = int64(7)
	basket     = int64(200)
	otherGrant = int64(100)
	maxPicks   = 10
	cohort     = 9
	maxBook    = 40
	// Buy and sell limits move in steps of 0.1 gnot.
	priceStep = int64(100000)
	// Chain blocks are about 3 seconds. 28800 blocks is one day.
	// Steps of +20%: 3 days, then 3 weeks, then 12 months, then one year forever.
	stepDay   = int64(28800)
	stepWeek  = int64(201600)
	stepMonth = int64(864000)
	stepYear  = int64(10368000)
)

type Space struct {
	Creator  address
	Name     string
	CoinName string
	Symbol   string
	Art      string
	Height   int64
}

var spaces []Space

var poolSymbol []string
var poolAmount []int64

type coinBook struct {
	Symbol string
	Path   string
	Token  *grc20.Token
	Ledger *grc20.PrivateLedger
}

var books []coinBook
var nextTokenID seqid.ID
var poolGnot int64
var pathHeight int64
var accrued int64
var saved int64
var bonusTotal int64
var coinBonus []int64
var coinOut []int64
var burnedAmt []int64

type Talk struct {
	From  string
	About string
	Text  string
}

var talk []Talk

type Order struct {
	ID     int64
	Symbol string
	Bid    bool
	Maker  address
	Price  int64
	Left   int64
	Lock   int64
}

var book []Order
var nextOrder int64 = 1

func Setup(cur realm, name, coinName, symbol, art string) {
	openSpace(cur, name, coinName, symbol, art, false)
}

func Join(cur realm, name, coinName, symbol, art string) {
	openSpace(cur, name, coinName, symbol, art, true)
}

func openSpace(cur realm, name, coinName, symbol, art string, poor bool) {
	mustDirect()
	caller := unsafe.OriginCaller()
	if mintedBy(caller) {
		panic("address already minted")
	}
	cost := fullMintCost()
	if poor {
		cost = poorMintCost()
	}
	if ugnotSent() < cost {
		panic("send " + strconv.FormatInt(cost, 10) + "ugnot")
	}
	poolGnot += ugnotSent()
	name = strings.TrimSpace(name)
	coinName = strings.TrimSpace(coinName)
	symbol = normalizeSymbol(symbol)
	art = cleanArt(art)

	if name == "" || len(name) > maxCoinName {
		panic("bad name")
	}
	if coinName == "" || len(coinName) > maxCoinName {
		panic("bad coin name")
	}
	if !validSymbol(symbol) {
		panic("bad symbol")
	}
	if taken(symbol) {
		panic("symbol taken")
	}

	spaces = append(spaces, Space{
		Creator:  caller,
		Name:     name,
		CoinName: coinName,
		Symbol:   symbol,
		Art:      art,
		Height:   runtime.ChainHeight(),
	})
	joinPool(cur, symbol, caller, poor)

	chain.Emit(
		"Register",
		"symbol", symbol,
		"creator", caller.String(),
		"template", templateID,
	)
}

func IsTaken(symbol string) bool {
	return taken(normalizeSymbol(symbol))
}

func Count() int {
	return len(spaces)
}

func Render(path string) string {
	if path == "mintquote" {
		return renderMint()
	}
	if path == "inventory" || strings.HasPrefix(path, "inventory:") {
		focus := ""
		if strings.HasPrefix(path, "inventory:") {
			focus = path[len("inventory:"):]
		}
		return renderInventory(focus)
	}
	if strings.HasPrefix(path, "account:") {
		return renderAccount(path[len("account:"):])
	}
	if strings.HasPrefix(path, "feed:") || path == "feed" {
		return renderFeed(path)
	}
	if strings.HasPrefix(path, "quote:") {
		return renderQuote(path[len("quote:"):])
	}
	path = normalizeSymbol(path)
	if path != "" {
		sp := find(path)
		if sp == nil {
			return "unknown symbol"
		}
		return renderOne(sp)
	}
	if len(spaces) == 0 {
		return "no spaces yet (origin)"
	}
	out := "spaces " + strconv.Itoa(len(spaces)) + "\n"
	for i := 0; i < len(spaces); i++ {
		out += spaces[i].Symbol + " " + spaces[i].Name + "\n"
	}
	return out
}

func renderOne(sp *Space) string {
	out := sp.CoinName + " (" + sp.Symbol + ")\n"
	out += "name: " + sp.Name + "\n"
	out += "supply: " + strconv.Itoa(int(supply)) + "\n"
	out += "decimals: " + strconv.Itoa(decimals) + "\n"
	out += "template: " + templateID + "\n"
	out += "creator: " + sp.Creator.String() + "\n"
	out += "grc20: " + tokenID(sp.Symbol) + "\n"
	out += "height: " + strconv.FormatInt(sp.Height, 10) + "\n"
	out += renderPoolQuote(sp.Symbol)
	out += renderWallet(sp.Symbol)
	out += renderPage(sp.Symbol)
	if sp.Art != "" {
		out += "\n" + sp.Art + "\n"
	}
	return out
}

func renderPoolQuote(symbol string) string {
	have := poolBalance(symbol)
	buy := int64(0)
	if have > 1 {
		buy = quoteBuy(symbol, have, 1)
	}
	sell := quoteSellQuoted(symbol, 1)
	base := int64(0)
	c := circulating()
	if c > 0 {
		base = unitRedeem() + shareOf(1, fundedAccrued(c), c)
	}
	return "POOL " + strconv.FormatInt(have, 10) + " " + strconv.FormatInt(buy, 10) + " " + strconv.FormatInt(sell, 10) + " " + strconv.FormatInt(base, 10) + "\n"
}

func renderQuote(raw string) string {
	parts := strings.Split(raw, ":")
	if len(parts) < 2 || len(parts) > 4 {
		return "bad quote"
	}
	symbol := normalizeSymbol(parts[0])
	n, err := strconv.Atoi(parts[1])
	if err != nil || find(symbol) == nil || n <= 0 {
		return "bad quote"
	}
	amount := int64(n)
	limit := int64(0)
	skip := ""
	if len(parts) >= 3 {
		p, err2 := strconv.Atoi(parts[2])
		if err2 != nil || p <= 0 {
			return "bad quote"
		}
		limit = int64(p)
	}
	if limit > 0 && limit%priceStep != 0 {
		return "tick: one decimal"
	}
	if len(parts) == 4 {
		skip = strings.TrimSpace(parts[3])
	}
	have := poolBalance(symbol)
	buy := int64(0)
	each := int64(0)
	if have > 1 && amount < have {
		buy = quoteBuy(symbol, have, amount)
		each = buy / amount
	}
	sell := int64(0)
	if amount <= circulating() {
		sell = amount*unitRedeem() + potShare(amount)
		if sell > poolGnot {
			sell = 0
		}
	}
	out := "buy: " + strconv.FormatInt(buy, 10) + "\neach: " + strconv.FormatInt(each, 10) + "\nsell: " + strconv.FormatInt(sell, 10) + "\n"
	if limit > 0 {
		out += walkBuyQuote(symbol, amount, limit, skip)
		out += walkSellQuote(symbol, amount, limit, skip)
	}
	return out
}

func cheapestOpen(prices []int64, lefts []int64, ids []int64, limit int64, high bool) int {
	best := -1
	for i := 0; i < len(lefts); i++ {
		if lefts[i] <= 0 {
			continue
		}
		if !high && prices[i] > limit {
			continue
		}
		if high && prices[i] < limit {
			continue
		}
		if best < 0 {
			best = i
			continue
		}
		better := prices[i] < prices[best]
		if high {
			better = prices[i] > prices[best]
		}
		if better || (prices[i] == prices[best] && ids[i] < ids[best]) {
			best = i
		}
	}
	return best
}

func coinsUnderState(symbol string, have, top, max, a, c, g int64) int64 {
	if top <= 0 || max <= 0 || have <= 1 {
		return 0
	}
	if max > have-1 {
		max = have - 1
	}
	_, floor := liftPaid(symbol, 1, 0)
	if floor > top {
		return 0
	}
	paid, _, _, each := chunkPaid(have, 1, a, c, g)
	if paid <= 0 || each <= 0 || each > top {
		return 0
	}
	lo := int64(1)
	hi := max
	best := int64(0)
	for lo <= hi {
		mid := (lo + hi) / 2
		_, _, _, e := chunkPaid(have, mid, a, c, g)
		if e > 0 && e <= top {
			best = mid
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return best
}

func walkBuyQuote(symbol string, coins, limit int64, skip string) string {
	have := poolBalance(symbol)
	a := accrued
	c := circulating()
	g := poolGnot
	prices := make([]int64, 0)
	lefts := make([]int64, 0)
	ids := make([]int64, 0)
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || book[i].Bid || book[i].Left <= 0 {
			continue
		}
		if skip != "" && strings.ToLower(book[i].Maker.String()) == strings.ToLower(skip) {
			continue
		}
		prices = append(prices, book[i].Price)
		lefts = append(lefts, book[i].Left)
		ids = append(ids, book[i].ID)
	}
	left := coins
	spent := int64(0)
	out := ""
	guard := 0
	for left > 0 && guard < 80 {
		guard++
		best := cheapestOpen(prices, lefts, ids, limit, false)
		askPrice := int64(-1)
		if best >= 0 {
			askPrice = prices[best]
		}
		poolPrice := int64(-1)
		if have > 1 {
			paid, _, _, each := chunkPaid(have, 1, a, c, g)
			paid, each = liftPaid(symbol, 1, paid)
			if paid > 0 && each > 0 && each <= limit {
				poolPrice = each
			}
		}
		if askPrice < 0 && poolPrice < 0 {
			break
		}
		if poolPrice >= 0 && (askPrice < 0 || poolPrice < askPrice) {
			top := limit
			if askPrice >= 0 && askPrice-1 < top {
				top = askPrice - 1
			}
			n := coinsUnderState(symbol, have, top, left, a, c, g)
			if n <= 0 {
				break
			}
			paid, newA, newG, each := chunkPaid(have, n, a, c, g)
			raised, each2 := liftPaid(symbol, n, paid)
			if raised > paid {
				newG += raised - paid
				paid = raised
				each = each2
			}
			out += "STEP buy-pool " + strconv.FormatInt(n, 10) + " " + strconv.FormatInt(each, 10) + " " + strconv.FormatInt(paid, 10) + "\n"
			a = newA
			g = newG
			c += n
			have -= n
			left -= n
			spent += paid
			continue
		}
		room := lefts[best]
		if room > left {
			room = left
		}
		cost := room * prices[best]
		out += "STEP buy-order " + strconv.FormatInt(room, 10) + " " + strconv.FormatInt(prices[best], 10) + " " + strconv.FormatInt(cost, 10) + "\n"
		lefts[best] -= room
		left -= room
		spent += cost
	}
	if left > 0 {
		out += "STEP buy-rest " + strconv.FormatInt(left, 10) + " " + strconv.FormatInt(limit, 10) + " 0\n"
	}
	out += "COST " + strconv.FormatInt(spent, 10) + "\n"
	return out
}

func walkSellQuote(symbol string, coins, limit int64, skip string) string {
	c := circulating()
	g := poolGnot
	prices := make([]int64, 0)
	lefts := make([]int64, 0)
	ids := make([]int64, 0)
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || !book[i].Bid || book[i].Left <= 0 {
			continue
		}
		if skip != "" && strings.ToLower(book[i].Maker.String()) == strings.ToLower(skip) {
			continue
		}
		prices = append(prices, book[i].Price)
		lefts = append(lefts, book[i].Left)
		ids = append(ids, book[i].ID)
	}
	left := coins
	got := int64(0)
	out := ""
	guard := 0
	for left > 0 && guard < 80 {
		guard++
		best := cheapestOpen(prices, lefts, ids, limit, true)
		bidPrice := int64(-1)
		if best >= 0 {
			bidPrice = prices[best]
		}
		unit := quoteSellQuoted(symbol, 1)
		if unit < limit {
			unit = -1
		}
		if bidPrice < 0 && unit < 0 {
			break
		}
		if unit >= 0 && (bidPrice < 0 || unit > bidPrice) {
			if left > c {
				break
			}
			payout := quoteSellQuoted(symbol, left)
			if payout <= 0 || payout > g {
				break
			}
			each := payout / left
			out += "STEP sell-pool " + strconv.FormatInt(left, 10) + " " + strconv.FormatInt(each, 10) + " " + strconv.FormatInt(payout, 10) + "\n"
			got += payout
			left = 0
			break
		}
		room := lefts[best]
		if room > left {
			room = left
		}
		cost := room * prices[best]
		out += "STEP sell-order " + strconv.FormatInt(room, 10) + " " + strconv.FormatInt(prices[best], 10) + " " + strconv.FormatInt(cost, 10) + "\n"
		lefts[best] -= room
		left -= room
		got += cost
	}
	if left > 0 {
		out += "STEP sell-rest " + strconv.FormatInt(left, 10) + " " + strconv.FormatInt(limit, 10) + " 0\n"
	}
	out += "BACK " + strconv.FormatInt(got, 10) + "\n"
	return out
}

func mustTick(price int64) {
	if price <= 0 || price%priceStep != 0 {
		panic("price must be one decimal, like 0.1 or 0.2")
	}
}

func mustDirect() {
	if unsafe.PreviousRealm().PkgPath() != "" {
		panic("direct call only")
	}
}

func reservedGnot() int64 {
	n := int64(0)
	for i := 0; i < len(book); i++ {
		if book[i].Bid && book[i].Lock > 0 {
			n += book[i].Lock
		}
	}
	return n
}

func realmGnot(cur realm) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return coinAmount(b.GetCoins(unsafe.CurrentRealm().Address()), "ugnot")
}

func mustPoolPay(cur realm, amount int64) {
	if amount <= 0 {
		panic("bad amount")
	}
	have := realmGnot(cur)
	hold := reservedGnot()
	if have < hold || have-hold < amount {
		panic("pool cannot pay")
	}
}

func ugnotSent() int64 {
	sent := unsafe.OriginSend()
	got := int64(0)
	for i := 0; i < len(sent); i++ {
		if sent[i].Denom == "ugnot" {
			got += sent[i].Amount
		}
	}
	return got
}

func joinPool(cur realm, symbol string, caller address, poor bool) {
	poolSymbol = append(poolSymbol, symbol)
	poolAmount = append(poolAmount, supply)
	coinBonus = append(coinBonus, 0)
	coinOut = append(coinOut, 0)
	burnedAmt = append(burnedAmt, 0)
	if pathHeight == 0 {
		pathHeight = runtime.ChainHeight()
	}
	mintGRC(cur, symbol)
	if poor {
		if poolBalance(symbol) < poorCoins {
			panic("pool short")
		}
		withdraw(symbol, poorCoins)
		credit(caller, symbol, poorCoins)
		return
	}
	held, amts := planBasket(symbol)
	for i := 0; i < len(held); i++ {
		withdraw(held[i], amts[i])
	}
	for i := 0; i < len(held); i++ {
		credit(caller, held[i], amts[i])
	}
}

func Buy(cur realm, symbol string, amount int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	have := poolBalance(symbol)
	if have <= 0 {
		panic("unknown coin")
	}
	cost := quoteBuy(symbol, have, amount)
	sent := ugnotSent()
	if sent < cost {
		panic("not enough gnot")
	}
	settleBuy(symbol, have, amount)
	withdraw(symbol, amount)
	credit(caller, symbol, amount)
	if sent > cost {
		pay(cur, caller, sent-cost)
	}
	chain.Emit(
		"Buy",
		"symbol", symbol,
		"amount", strconv.FormatInt(amount, 10),
		"cost", strconv.FormatInt(cost, 10),
		"buyer", caller.String(),
	)
}

func Sell(cur realm, symbol string, amount int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if poolIndex(symbol) < 0 {
		panic("unknown coin")
	}
	if amount <= 0 || balanceOf(caller, symbol) < amount {
		panic("not enough coins")
	}
	fundGuide()
	payout := quoteSellCoin(symbol, amount)
	mustPoolPay(cur, payout)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := unsafe.CurrentRealm().Address()
	if coinAmount(b.GetCoins(realmAddr), "ugnot") < payout {
		panic("pool cannot pay")
	}
	settleSell(symbol, amount)
	debit(caller, symbol, amount)
	deposit(symbol, amount)
	b.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", payout)})
	chain.Emit(
		"Sell",
		"symbol", symbol,
		"amount", strconv.FormatInt(amount, 10),
		"paid", strconv.FormatInt(payout, 10),
		"seller", caller.String(),
	)
}

func Burn(cur realm, symbol string, amount int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	i := poolIndex(symbol)
	if i < 0 {
		panic("unknown coin")
	}
	if amount <= 0 || balanceOf(caller, symbol) < amount {
		panic("not enough coins")
	}
	burnCoin(caller, symbol, amount)
	chain.Emit(
		"Burn",
		"symbol", symbol,
		"amount", strconv.FormatInt(amount, 10),
		"by", caller.String(),
	)
}

func Send(cur realm, symbol, to string, amount int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	to = normalizeSymbol(to)
	sp := find(to)
	if sp == nil {
		panic("unknown coin")
	}
	if sp.Creator == caller {
		panic("not to yourself")
	}
	if amount <= 0 {
		panic("bad amount")
	}
	ownSymbol(caller)
	move(symbol, caller, sp.Creator, amount)
	chain.Emit(
		"Send",
		"symbol", symbol,
		"amount", strconv.FormatInt(amount, 10),
		"to", to,
		"from", caller.String(),
	)
}

func RedeemExtra(cur realm) {
	mustDirect()
	caller := unsafe.OriginCaller()
	lines := orderedHoldings(caller)
	if len(lines) <= maxPicks {
		panic("no extra coins")
	}
	extra := lines[maxPicks:]
	total := int64(0)
	for i := 0; i < len(extra); i++ {
		total += extra[i].Amount
	}
	fundGuide()
	payout := int64(0)
	for i := 0; i < len(extra); i++ {
		payout += quoteSellCoin(extra[i].Symbol, extra[i].Amount)
	}
	mustPoolPay(cur, payout)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := unsafe.CurrentRealm().Address()
	for i := 0; i < len(extra); i++ {
		settleSell(extra[i].Symbol, extra[i].Amount)
		debit(caller, extra[i].Symbol, extra[i].Amount)
		deposit(extra[i].Symbol, extra[i].Amount)
	}
	b.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", payout)})
	chain.Emit(
		"RedeemExtra",
		"amount", strconv.FormatInt(total, 10),
		"paid", strconv.FormatInt(payout, 10),
		"seller", caller.String(),
	)
}

func SetArt(cur realm, symbol, art string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	sp.Art = cleanArt(art)
}

func AddArt(cur realm, symbol, art string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	extra := strings.TrimSpace(cleanArt(art))
	if extra == "" {
		panic("nothing to add")
	}
	body := sp.Art
	if body != "" {
		body += "\n"
	}
	body += extra
	if len(body) > maxArt {
		panic("art too long")
	}
	sp.Art = body
}

func expandBreaks(s string) string {
	if len(s) > maxArt*2 {
		panic("art too long")
	}
	return strings.Replace(s, "\\n", "\n", -1)
}

func cleanArt(art string) string {
	art = expandBreaks(art)
	if len(art) > maxArt {
		panic("art too long")
	}
	line := 0
	for i := 0; i < len(art); i++ {
		c := art[i]
		if c == '\n' {
			line = 0
			continue
		}
		if c < 32 || c > 126 {
			panic("art must be plain ascii")
		}
		line++
		if line > maxArtLine {
			panic("art line too long")
		}
	}
	return art
}

func Say(cur realm, text string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	from := ownSymbol(caller)
	about, body := splitAbout(text)
	body = cleanArt(body)
	if strings.TrimSpace(body) == "" {
		panic("nothing to say")
	}
	if about != "" && find(about) == nil {
		panic("unknown coin")
	}
	if balanceOf(caller, from) < 1 {
		panic("need one of your coins")
	}
	i := poolIndex(from)
	if i < 0 {
		panic("unknown coin")
	}
	burnCoin(caller, from, 1)
	talk = append(talk, Talk{from, about, body})
	chain.Emit("Say", "from", from, "about", about, "burned", "1")
}

func splitAbout(text string) (string, string) {
	raw := strings.TrimSpace(text)
	low := strings.ToLower(raw)
	if !strings.HasPrefix(low, "coin:") {
		return "", raw
	}
	rest := strings.TrimSpace(raw[len("coin:"):])
	end := 0
	for end < len(rest) && rest[end] != ' ' && rest[end] != '\n' && rest[end] != '\t' {
		end++
	}
	about := normalizeSymbol(rest[:end])
	if !validSymbol(about) {
		panic("bad ticker")
	}
	body := ""
	if end < len(rest) {
		body = strings.TrimSpace(rest[end:])
	}
	return about, body
}

func Ask(cur realm, symbol string, coins, price int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	if coins <= 0 || price <= 0 || mul(coins, price) <= 0 {
		panic("bad amount")
	}
	mustTick(price)
	if countBook(symbol) >= maxBook {
		panic("book full")
	}
	hold(caller, symbol, coins)
	book = append(book, Order{nextOrder, symbol, false, caller, price, coins, 0})
	nextOrder++
	chain.Emit("Ask", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func Bid(cur realm, symbol string, coins, price int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	cost := mul(coins, price)
	if coins <= 0 || price <= 0 || cost <= 0 {
		panic("bad amount")
	}
	mustTick(price)
	if countBook(symbol) >= maxBook {
		panic("book full")
	}
	sent := ugnotSent()
	if sent < cost {
		panic("not enough gnot")
	}
	book = append(book, Order{nextOrder, symbol, true, caller, price, coins, cost})
	nextOrder++
	if sent > cost {
		pay(cur, caller, sent-cost)
	}
	chain.Emit("Bid", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func DropOrder(cur realm, id int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	for i := 0; i < len(book); i++ {
		if book[i].ID != id {
			continue
		}
		if book[i].Maker != caller {
			panic("not your order")
		}
		if book[i].Bid {
			pay(cur, caller, book[i].Lock)
		} else if book[i].Left > 0 {
			release(caller, book[i].Symbol, book[i].Left)
		}
		book = append(book[:i], book[i+1:]...)
		return
	}
	panic("no such order")
}

func BuyBook(cur realm, symbol string, coins, price int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	if coins <= 0 || price <= 0 {
		panic("bad amount")
	}
	mustTick(price)
	need := mul(coins, price)
	sent := ugnotSent()
	if sent < need {
		panic("not enough gnot")
	}
	left := coins
	spent := int64(0)
	for left > 0 {
		idx := pickAsk(symbol, caller)
		askPrice := int64(-1)
		if idx >= 0 && book[idx].Price <= price {
			askPrice = book[idx].Price
		}
		poolPrice := nextPoolBuy(symbol)
		if poolPrice < 0 || poolPrice > price {
			poolPrice = -1
		}
		if askPrice < 0 && poolPrice < 0 {
			break
		}
		if poolPrice >= 0 && (askPrice < 0 || poolPrice < askPrice) {
			top := price
			if askPrice >= 0 && askPrice-1 < top {
				top = askPrice - 1
			}
			n := poolCoinsUnder(symbol, top, left)
			if n <= 0 {
				break
			}
			spent += takePool(caller, symbol, n)
			left -= n
			continue
		}
		room := book[idx].Left
		if room > left {
			room = left
		}
		cost := room * book[idx].Price
		release(caller, symbol, room)
		pay(cur, book[idx].Maker, cost)
		book[idx].Left -= room
		spent += cost
		left -= room
		if book[idx].Left == 0 {
			book = append(book[:idx], book[idx+1:]...)
		}
	}
	lock := int64(0)
	if left > 0 {
		if countBook(symbol) >= maxBook {
			panic("book full")
		}
		lock = mul(left, price)
		book = append(book, Order{nextOrder, symbol, true, caller, price, left, lock})
		nextOrder++
	}
	if sent > spent+lock {
		pay(cur, caller, sent-spent-lock)
	}
	chain.Emit("BuyBook", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func SellBook(cur realm, symbol string, coins, price int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if coins <= 0 || price <= 0 || balanceOf(caller, symbol) < coins {
		panic("not enough coins")
	}
	mustTick(price)
	fundGuide()
	left := coins
	for left > 0 {
		idx := pickBid(symbol, caller)
		bidPrice := int64(-1)
		if idx >= 0 && book[idx].Price >= price {
			bidPrice = book[idx].Price
		}
		unit := poolUnitSell(symbol)
		if unit < price {
			unit = -1
		}
		if bidPrice < 0 && unit < 0 {
			break
		}
		if unit >= 0 && (bidPrice < 0 || unit > bidPrice) {
			n := poolSellable(cur, symbol, price, left)
			if n <= 0 {
				break
			}
			givePool(cur, caller, symbol, n)
			left -= n
			if left == 0 {
				break
			}
			continue
		}
		room := book[idx].Left
		if room > left {
			room = left
		}
		cost := room * book[idx].Price
		if cost <= 0 || cost > book[idx].Lock {
			panic("book broke")
		}
		hold(caller, symbol, room)
		release(book[idx].Maker, symbol, room)
		pay(cur, caller, cost)
		book[idx].Lock -= cost
		book[idx].Left -= room
		left -= room
		if book[idx].Left == 0 {
			if book[idx].Lock > 0 {
				pay(cur, book[idx].Maker, book[idx].Lock)
			}
			book = append(book[:idx], book[idx+1:]...)
		}
	}
	if left > 0 {
		if countBook(symbol) >= maxBook {
			panic("book full")
		}
		hold(caller, symbol, left)
		book = append(book, Order{nextOrder, symbol, false, caller, price, left, 0})
		nextOrder++
	}
	chain.Emit("SellBook", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func quoteSell(amount int64) int64 {
	if amount <= 0 || amount > circulating() {
		panic("bad amount")
	}
	payout := amount*unitRedeem() + potShare(amount)
	if payout <= 0 {
		panic("amount too small")
	}
	if payout > poolGnot {
		panic("pool cannot pay")
	}
	return payout
}

func circulating() int64 {
	vault := unsafe.CurrentRealm().Address()
	total := int64(0)
	for i := 0; i < len(books); i++ {
		have := books[i].Token.TotalSupply()
		held := books[i].Token.BalanceOf(vault)
		if have > held {
			total += have - held
		}
	}
	for i := 0; i < len(book); i++ {
		if !book[i].Bid && book[i].Left > 0 {
			total += book[i].Left
		}
	}
	return total
}

func quoteSellCoin(symbol string, amount int64) int64 {
	bonus := bonusShare(symbol, amount)
	payout := quoteSell(amount) + bonus
	free := poolGnot - saved - bonusTotal + bonus
	if payout > free {
		panic("pool cannot pay")
	}
	return payout
}

func quoteSellQuoted(symbol string, amount int64) int64 {
	c := circulating()
	if amount <= 0 || c <= 0 || amount > c {
		return 0
	}
	payout := amount*unitRedeem() + shareOf(amount, fundedAccrued(c), c) + bonusShare(symbol, amount)
	if payout <= 0 || payout > poolGnot {
		return 0
	}
	return payout
}

func potShare(amount int64) int64 {
	return shareOf(amount, accrued, circulating())
}

func shareOf(amount, a, c int64) int64 {
	if amount <= 0 || c <= 0 || amount > c || a <= 0 {
		return 0
	}
	pay := a * amount / c
	room := premiumRoom(c) * amount / c
	if pay > room {
		pay = room
	}
	if pay > a {
		return a
	}
	return pay
}

func blocksIn() int64 {
	if pathHeight == 0 {
		return 0
	}
	y := runtime.ChainHeight() - pathHeight
	if y < 0 {
		return 0
	}
	return y
}

func guideSteps() int64 {
	y := blocksIn()
	if y <= 0 {
		return 0
	}
	if y < 3*stepDay {
		return y / stepDay
	}
	y -= 3 * stepDay
	if y < 3*stepWeek {
		return 3 + y/stepWeek
	}
	y -= 3 * stepWeek
	if y < 12*stepMonth {
		return 6 + y/stepMonth
	}
	y -= 12 * stepMonth
	return 18 + y/stepYear
}

func guideRedeem() int64 {
	return unitRedeem() * (100 + 20*guideSteps()) / 100
}

func fullMintCost() int64 {
	return guideRedeem() * basket * 100 / 95
}

func poorMintCost() int64 {
	return poorFee * guideRedeem() / unitRedeem()
}

func premiumRoom(c int64) int64 {
	gr := guideRedeem()
	floor := unitRedeem()
	if c <= 0 || gr <= floor {
		return 0
	}
	return c * (gr - floor)
}

func fundedAccrued(c int64) int64 {
	room := premiumRoom(c)
	a := accrued
	if a > room {
		a = room
	}
	short := room - a
	if short > saved {
		short = saved
	}
	if short < 0 {
		short = 0
	}
	return a + short
}

func vaultCapAt(c int64) int64 {
	if c <= 0 {
		return 0
	}
	return c * unitRedeem() * 20 / 100
}

func fundGuide() {
	c := circulating()
	if c <= 0 || saved <= 0 {
		return
	}
	short := premiumRoom(c) - accrued
	if short <= 0 {
		return
	}
	if short > saved {
		short = saved
	}
	saved -= short
	accrued += short
}

func addBonus(symbol string, amt int64) {
	if amt <= 0 {
		return
	}
	i := poolIndex(symbol)
	if i < 0 {
		return
	}
	for len(coinBonus) <= i {
		coinBonus = append(coinBonus, 0)
	}
	coinBonus[i] += amt
	bonusTotal += amt
}

func noteOut(symbol string, amt int64) {
	i := poolIndex(symbol)
	if i < 0 {
		return
	}
	for len(coinOut) <= i {
		coinOut = append(coinOut, 0)
	}
	coinOut[i] += amt
	if coinOut[i] < 0 {
		coinOut[i] = 0
	}
}

func bonusShare(symbol string, amount int64) int64 {
	i := poolIndex(symbol)
	if i < 0 || amount <= 0 || i >= len(coinBonus) || i >= len(coinOut) {
		return 0
	}
	if coinOut[i] <= 0 || coinBonus[i] <= 0 {
		return 0
	}
	n := amount
	if n > coinOut[i] {
		n = coinOut[i]
	}
	return coinBonus[i] * n / coinOut[i]
}

func takeBonus(symbol string, amount int64) int64 {
	pay := bonusShare(symbol, amount)
	if pay <= 0 {
		return 0
	}
	i := poolIndex(symbol)
	coinBonus[i] -= pay
	bonusTotal -= pay
	if coinBonus[i] < 0 {
		coinBonus[i] = 0
	}
	if bonusTotal < 0 {
		bonusTotal = 0
	}
	return pay
}

func renderMint() string {
	out := "full: " + strconv.FormatInt(fullMintCost(), 10) + "\n"
	out += "poor: " + strconv.FormatInt(poorMintCost(), 10) + "\n"
	out += "guide: " + strconv.FormatInt(guideRedeem(), 10) + "\n"
	out += "vault: " + strconv.FormatInt(saved, 10) + "\n"
	out += "blocks: " + strconv.FormatInt(blocksIn(), 10) + "\n"
	return out
}

func keepFor(gnot, c, a int64) int64 {
	if pathHeight == 0 {
		return 3
	}
	back := c * unitRedeem()
	cush := gnot - back - a - saved - bonusTotal
	if cush < 0 {
		cush = 0
	}
	need := back * 20 * guideSteps() / 100
	ceiling := need + back*20/100
	if cush < need {
		return 3
	}
	if cush < ceiling {
		return 1
	}
	return 0
}

func scarcityAt(rem int64) int64 {
	base := unitMint()
	if rem <= 0 {
		panic("bad amount")
	}
	price := base * 105 * supply / (100 * rem)
	if price < base {
		return base
	}
	return price
}

func chunkPaid(have, n, a, c, g int64) (int64, int64, int64, int64) {
	if n <= 0 || have <= 1 || n >= have {
		return -1, a, g, -1
	}
	last := scarcityAt(have - n + 1)
	base := unitMint()
	premium := last - base
	premSum := n * premium
	keep := keepFor(g, c, a)
	toPot := premSum - premSum*keep/4
	join := int64(0)
	newA := a + toPot
	if c > 0 {
		join = n * (a + toPot) / c
		newA = a + toPot + join
	}
	paid := n*last + join
	each := last
	if c > 0 {
		each = last + (a+toPot)/c
	}
	return paid, newA, g + paid, each
}

func quoteChunk(have, n int64) (int64, int64, int64) {
	if n <= 0 || n >= have {
		panic("bad amount")
	}
	paid, newA, newG, each := chunkPaid(have, n, accrued, circulating(), poolGnot)
	if paid <= 0 || each <= 0 {
		panic("bad amount")
	}
	return paid, newA, newG
}

func chunkPrice(have, n int64) int64 {
	paid, newA, newG, each := chunkPaid(have, n, accrued, circulating(), poolGnot)
	if paid < 0 || newA < 0 || newG < 0 {
		return -1
	}
	return each
}

func holderRedeem(symbol string) int64 {
	v := quoteSellQuoted(symbol, 1)
	if v < unitRedeem() {
		return unitRedeem()
	}
	return v
}

func liftPaid(symbol string, n, paid int64) (int64, int64) {
	due := int64(0)
	if n > 0 {
		one := holderRedeem(symbol)
		if one > 0 && n <= (1<<62)/one {
			due = n * one
		}
	}
	if due > paid {
		paid = due
	}
	each := int64(0)
	if n > 0 && paid > 0 {
		each = paid / n
	}
	return paid, each
}

func quoteBuy(symbol string, have, amount int64) int64 {
	paid, _, _ := quoteChunk(have, amount)
	paid, _ = liftPaid(symbol, amount, paid)
	if paid <= 0 {
		panic("bad amount")
	}
	return paid
}

func settleBuy(symbol string, have, amount int64) int64 {
	fundGuide()
	paid, a, g := quoteChunk(have, amount)
	raised, _ := liftPaid(symbol, amount, paid)
	if raised > paid {
		g += raised - paid
		paid = raised
	}
	growth := a - accrued
	if growth < 0 {
		growth = 0
	}
	cAfter := circulating() + amount
	roomA := premiumRoom(cAfter) - accrued
	if roomA < 0 {
		roomA = 0
	}
	toA := growth
	if toA > roomA {
		toA = roomA
	}
	excess := growth - toA
	if excess > 0 {
		room := vaultCapAt(cAfter) - saved
		if room < 0 {
			room = 0
		}
		take := excess / 5
		if take > room {
			take = room
		}
		saved += take
		addBonus(symbol, excess-take)
	}
	accrued = accrued + toA
	poolGnot = g
	return paid
}

func settleSell(symbol string, amount int64) {
	share := potShare(amount)
	bonus := takeBonus(symbol, amount)
	base := amount * unitRedeem()
	accrued -= share
	poolGnot -= base + share + bonus
	if poolGnot < saved+bonusTotal || poolGnot < 0 {
		panic("pool cannot pay")
	}
}

func spot(a, c, rem int64) int64 {
	if rem <= 1 {
		return -1
	}
	return chunkPrice(rem, 1)
}

func nextPoolBuy(symbol string) int64 {
	have := poolBalance(symbol)
	if have <= 1 {
		return -1
	}
	price := spot(accrued, circulating(), have)
	_, each := liftPaid(symbol, 1, price)
	if each <= 0 {
		return -1
	}
	return each
}

func poolCoinsUnder(symbol string, top, max int64) int64 {
	if top <= 0 || max <= 0 {
		return 0
	}
	have := poolBalance(symbol)
	if have <= 1 {
		return 0
	}
	if max > have-1 {
		max = have - 1
	}
	_, floor := liftPaid(symbol, 1, 0)
	if floor > top {
		return 0
	}
	lo := int64(1)
	hi := max
	best := int64(0)
	for lo <= hi {
		mid := (lo + hi) / 2
		if chunkPrice(have, mid) <= top {
			best = mid
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return best
}

func unitMint() int64 {
	return mintFee / basket
}

func unitRedeem() int64 {
	return mintFee * 95 / (basket * 100)
}

func backingGnot() int64 {
	return circulating() * unitRedeem()
}

func cushionGnot() int64 {
	c := poolGnot - backingGnot() - accrued - saved - bonusTotal
	if c < 0 {
		return 0
	}
	return c
}

func pathNeed() int64 {
	if pathHeight == 0 {
		return 0
	}
	return backingGnot() * 20 * guideSteps() / 100
}

func pathCeiling() int64 {
	return pathNeed() + backingGnot()*20/100
}

func poolKeepQuarters() int64 {
	if pathHeight == 0 {
		return 3
	}
	c := cushionGnot()
	if c < pathNeed() {
		return 3
	}
	if c < pathCeiling() {
		return 1
	}
	return 0
}

func takePool(caller address, symbol string, n int64) int64 {
	have := poolBalance(symbol)
	cost := quoteBuy(symbol, have, n)
	settleBuy(symbol, have, n)
	withdraw(symbol, n)
	credit(caller, symbol, n)
	return cost
}

func poolUnitSell(symbol string) int64 {
	return quoteSellQuoted(symbol, 1)
}

func poolSellQuote(cur realm, symbol string, amount int64) int64 {
	if amount <= 0 || amount > circulating() {
		return 0
	}
	bonus := bonusShare(symbol, amount)
	payout := amount*unitRedeem() + potShare(amount) + bonus
	if payout <= 0 {
		return 0
	}
	free := poolGnot - saved - bonusTotal + bonus
	if payout > free || payout > poolGnot {
		return 0
	}
	have := realmGnot(cur)
	hold := reservedGnot()
	if have < hold || have-hold < payout {
		return 0
	}
	return payout
}

func poolSellable(cur realm, symbol string, price, max int64) int64 {
	if price <= 0 || max <= 0 {
		return 0
	}
	c := circulating()
	if max > c {
		max = c
	}
	if max <= 0 {
		return 0
	}
	lo := int64(1)
	hi := max
	best := int64(0)
	for lo <= hi {
		mid := (lo + hi) / 2
		payout := poolSellQuote(cur, symbol, mid)
		if payout > 0 && payout/mid >= price {
			best = mid
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return best
}

func givePool(cur realm, caller address, symbol string, n int64) {
	fundGuide()
	payout := quoteSellCoin(symbol, n)
	mustPoolPay(cur, payout)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := unsafe.CurrentRealm().Address()
	settleSell(symbol, n)
	debit(caller, symbol, n)
	deposit(symbol, n)
	b.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", payout)})
}

func poolCoins() int64 {
	total := int64(0)
	for i := 0; i < len(poolAmount); i++ {
		total += poolAmount[i]
	}
	return total
}

func poolIndex(symbol string) int {
	for i := 0; i < len(poolSymbol); i++ {
		if poolSymbol[i] == symbol {
			return i
		}
	}
	return -1
}

func deposit(symbol string, amount int64) {
	i := poolIndex(symbol)
	if i < 0 {
		panic("unknown coin")
	}
	poolAmount[i] += amount
}

func credit(owner address, symbol string, amount int64) {
	if amount <= 0 {
		return
	}
	move(symbol, unsafe.CurrentRealm().Address(), owner, amount)
	noteOut(symbol, amount)
}

func debit(owner address, symbol string, amount int64) {
	if amount <= 0 {
		return
	}
	move(symbol, owner, unsafe.CurrentRealm().Address(), amount)
	noteOut(symbol, -amount)
}

func hold(owner address, symbol string, amount int64) {
	if amount <= 0 || balanceOf(owner, symbol) < amount {
		panic("not enough coins")
	}
	move(symbol, owner, unsafe.CurrentRealm().Address(), amount)
}

func release(owner address, symbol string, amount int64) {
	if amount <= 0 {
		return
	}
	vault := unsafe.CurrentRealm().Address()
	free := balanceOf(vault, symbol) - poolBalance(symbol)
	if free < amount {
		panic("escrow short")
	}
	move(symbol, vault, owner, amount)
}

func balanceOf(owner address, symbol string) int64 {
	b := findBook(symbol)
	if b == nil {
		return 0
	}
	return b.Token.BalanceOf(owner)
}

func move(symbol string, from, to address, amount int64) {
	if amount <= 0 {
		panic("bad amount")
	}
	if from == to {
		return
	}
	b := mustBook(symbol)
	checkErr(b.Ledger.Transfer(from, to, amount))
}

func burnCoin(owner address, symbol string, amount int64) {
	if amount <= 0 {
		panic("bad amount")
	}
	b := mustBook(symbol)
	checkErr(b.Ledger.Burn(owner, amount))
	i := poolIndex(symbol)
	if i >= 0 {
		burnedAmt[i] += amount
	}
}

func tokenID(symbol string) string {
	b := findBook(symbol)
	if b != nil && b.Path != "" {
		return b.Path
	}
	return realmPath + "." + symbol
}

func mintGRC(cur realm, symbol string) {
	if findBook(symbol) != nil {
		panic("already minted")
	}
	token, ledger := grc20.NewToken(grcName(symbol), symbol, decimals, nextTokenID.Next(), cur)
	vault := unsafe.CurrentRealm().Address()
	checkErr(ledger.Mint(vault, supply))
	path := grc20reg.Register(cross(cur), token, symbol)
	books = append(books, coinBook{symbol, path, token, ledger})
}

func grcName(symbol string) string {
	name := symbol
	sp := find(symbol)
	if sp != nil && sp.CoinName != "" {
		name = sp.CoinName
	}
	for i := 0; i < len(name); i++ {
		if name[i] < 32 || name[i] == 127 {
			return symbol
		}
	}
	return name
}

func findBook(symbol string) *coinBook {
	for i := 0; i < len(books); i++ {
		if books[i].Symbol == symbol {
			return &books[i]
		}
	}
	return nil
}

func mustBook(symbol string) *coinBook {
	b := findBook(symbol)
	if b == nil {
		panic("unknown coin")
	}
	return b
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func Transfer(cur realm, symbol string, to address, amount int64) {
	symbol = normalizeSymbol(symbol)
	from := cur.Previous().Address()
	vault := unsafe.CurrentRealm().Address()
	if from == vault || to == vault {
		panic("use the pool")
	}
	if amount <= 0 {
		panic("bad amount")
	}
	b := mustBook(symbol)
	teller := b.Ledger.ImpersonateTeller(from)
	checkErr(teller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, symbol string, spender address, amount int64) {
	symbol = normalizeSymbol(symbol)
	if amount < 0 {
		panic("bad amount")
	}
	owner := cur.Previous().Address()
	b := mustBook(symbol)
	teller := b.Ledger.ImpersonateTeller(owner)
	checkErr(teller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, symbol string, from, to address, amount int64) {
	symbol = normalizeSymbol(symbol)
	vault := unsafe.CurrentRealm().Address()
	if from == vault || to == vault {
		panic("use the pool")
	}
	if amount <= 0 {
		panic("bad amount")
	}
	spender := cur.Previous().Address()
	b := mustBook(symbol)
	teller := b.Ledger.ImpersonateTeller(spender)
	checkErr(teller.TransferFrom(0, cur, from, to, amount))
}

func BalanceOf(symbol string, owner address) int64 {
	return balanceOf(owner, normalizeSymbol(symbol))
}

func TotalSupply(symbol string) int64 {
	symbol = normalizeSymbol(symbol)
	b := findBook(symbol)
	if b == nil {
		return 0
	}
	return b.Token.TotalSupply()
}

func Allowance(symbol string, owner, spender address) int64 {
	symbol = normalizeSymbol(symbol)
	b := findBook(symbol)
	if b == nil {
		return 0
	}
	return b.Token.Allowance(owner, spender)
}

func mintedBy(caller address) bool {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == caller {
			return true
		}
	}
	return false
}

func kindsHeld(owner address) int {
	n := 0
	for i := 0; i < len(books); i++ {
		if books[i].Token.BalanceOf(owner) > 0 {
			n++
		}
	}
	return n
}

type bagLine struct {
	Symbol string
	Amount int64
}

func orderedHoldings(owner address) []bagLine {
	own := ""
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == owner {
			own = spaces[i].Symbol
			break
		}
	}
	lines := make([]bagLine, 0)
	for i := 0; i < len(books); i++ {
		amt := books[i].Token.BalanceOf(owner)
		if amt > 0 {
			lines = append(lines, bagLine{books[i].Symbol, amt})
		}
	}
	for i := 1; i < len(lines); i++ {
		item := lines[i]
		j := i
		for j > 0 && bagBefore(item, lines[j-1], own) {
			lines[j] = lines[j-1]
			j--
		}
		lines[j] = item
	}
	return lines
}

func bagBefore(a, b bagLine, own string) bool {
	if a.Symbol == own && b.Symbol != own {
		return true
	}
	if b.Symbol == own && a.Symbol != own {
		return false
	}
	if a.Amount != b.Amount {
		return a.Amount > b.Amount
	}
	return a.Symbol < b.Symbol
}

func coinAmount(coins chain.Coins, denom string) int64 {
	for i := 0; i < len(coins); i++ {
		if coins[i].Denom == denom {
			return coins[i].Amount
		}
	}
	return 0
}

func poolBalance(symbol string) int64 {
	for i := 0; i < len(poolSymbol); i++ {
		if poolSymbol[i] == symbol {
			return poolAmount[i]
		}
	}
	return 0
}

func withdraw(symbol string, amt int64) {
	for i := 0; i < len(poolSymbol); i++ {
		if poolSymbol[i] != symbol {
			continue
		}
		if poolAmount[i] < amt {
			panic("pool short")
		}
		poolAmount[i] -= amt
		return
	}
	panic("pool short")
}

func valueAt(i int, guide int64) int64 {
	v := guide
	if i >= 0 && i < len(coinOut) && i < len(coinBonus) && coinOut[i] > 0 && coinBonus[i] > 0 {
		v += coinBonus[i] / coinOut[i]
	}
	return v
}

func planBasket(own string) ([]string, []int64) {
	n := len(poolSymbol)
	ownAt := n - 1
	if ownAt < 0 || poolSymbol[ownAt] != own {
		ownAt = poolIndex(own)
	}
	if ownAt < 0 {
		panic("unknown coin")
	}
	start := 0
	if n > cohort {
		start = n - cohort
	}
	guide := guideRedeem()
	ids := make([]int, 0)
	price := make([]int64, 0)
	for i := start; i < n; i++ {
		if i == ownAt || poolAmount[i] < 1 {
			continue
		}
		p := valueAt(i, guide)
		if p <= 0 {
			continue
		}
		ids = append(ids, i)
		price = append(price, p)
	}
	for i := 1; i < len(price); i++ {
		j := i
		for j > 0 && (price[j] > price[j-1] || (price[j] == price[j-1] && poolSymbol[ids[j]] < poolSymbol[ids[j-1]])) {
			price[j], price[j-1] = price[j-1], price[j]
			ids[j], ids[j-1] = ids[j-1], ids[j]
			j--
		}
	}
	ownPrice := valueAt(ownAt, guide)
	budget := basket*guide - otherGrant*ownPrice
	if budget < 0 {
		budget = 0
	}
	for len(ids) > 0 {
		share := budget / int64(len(ids))
		if price[0] <= share {
			break
		}
		ids = ids[1:]
		price = price[1:]
	}
	raw := make([]int64, len(ids))
	got := int64(0)
	if len(ids) > 0 {
		share := budget / int64(len(ids))
		spent := int64(0)
		for i := 0; i < len(ids); i++ {
			take := share / price[i]
			room := poolAmount[ids[i]]
			if take > room {
				take = room
			}
			raw[i] = take
			spent += take * price[i]
			got += take
		}
		left := budget - spent
		guard := 0
		for left > 0 && guard < 500 {
			guard++
			best := -1
			bestVal := int64(0)
			for i := 0; i < len(ids); i++ {
				if price[i] > left || raw[i] >= poolAmount[ids[i]] {
					continue
				}
				val := raw[i] * price[i]
				if best < 0 || val < bestVal || (val == bestVal && price[i] < price[best]) {
					best = i
					bestVal = val
				}
			}
			if best < 0 {
				break
			}
			raw[best]++
			left -= price[best]
			got++
		}
	}
	ownAmt := otherGrant
	if got == 0 {
		ownAmt = basket
	}
	if poolAmount[ownAt] < ownAmt {
		panic("pool short")
	}
	held := make([]string, 0)
	amts := make([]int64, 0)
	held = append(held, own)
	amts = append(amts, ownAmt)
	for i := 0; i < len(ids); i++ {
		if raw[i] <= 0 {
			continue
		}
		held = append(held, poolSymbol[ids[i]])
		amts = append(amts, raw[i])
	}
	return held, amts
}

func outstanding() int64 {
	total := int64(len(poolSymbol)) * supply
	for i := 0; i < len(poolAmount); i++ {
		total -= poolAmount[i]
	}
	if total < 0 {
		return 0
	}
	return total
}

func coinName(symbol string) string {
	sp := find(symbol)
	if sp == nil || sp.Name == "" {
		return symbol
	}
	return sp.Name
}

func parseAddr(raw string) (address, bool) {
	raw = strings.TrimSpace(raw)
	if len(raw) < 39 || raw[0] != 'g' || raw[1] != '1' {
		return address(""), false
	}
	return address(raw), true
}

func sameAddr(owner address, raw string) bool {
	return strings.ToLower(owner.String()) == strings.ToLower(strings.TrimSpace(raw))
}

func renderAccount(raw string) string {
	raw = strings.TrimSpace(raw)
	out := "address: " + strings.ToLower(raw) + "\n"
	out += "created: "
	n := 0
	var who address
	foundWho := false
	for i := 0; i < len(spaces); i++ {
		if sameAddr(spaces[i].Creator, raw) {
			n++
			if !foundWho {
				who = spaces[i].Creator
				foundWho = true
			}
		}
	}
	if !foundWho {
		parsed, ok := parseAddr(raw)
		if ok {
			who = parsed
			foundWho = true
		}
	}
	out += strconv.Itoa(n) + "\n"
	held := 0
	if foundWho {
		held = kindsHeld(who)
	}
	out += "held: " + strconv.Itoa(held) + "\n"
	firstArt := ""
	for i := 0; i < len(spaces); i++ {
		if !sameAddr(spaces[i].Creator, raw) {
			continue
		}
		sp := spaces[i]
		out += "COIN " + sp.Symbol + "\n"
		out += "name: " + sp.Name + "\n"
		out += "coin: " + sp.CoinName + "\n"
		if firstArt == "" && sp.Art != "" {
			firstArt = sp.Art
		}
	}
	out += "WALLET\n"
	if foundWho {
		lines := orderedHoldings(who)
		show := len(lines)
		if show > maxPicks {
			show = maxPicks
		}
		for i := 0; i < show; i++ {
			out += strconv.FormatInt(lines[i].Amount, 10) + " " + lines[i].Symbol + "\n"
		}
		if len(lines) > maxPicks {
			extra := int64(0)
			for i := maxPicks; i < len(lines); i++ {
				extra += lines[i].Amount
			}
			out += "EXTRA " + strconv.Itoa(len(lines)-maxPicks) + " " + strconv.FormatInt(extra, 10) + "\n"
		}
	}
	if firstArt != "" {
		out += "ART\n" + firstArt + "\n"
	}
	return out
}

func renderInventory(focus string) string {
	focus = normalizeSymbol(focus)
	if focus != "" && find(focus) == nil {
		return "unknown symbol"
	}
	total := int64(0)
	for i := 0; i < len(poolAmount); i++ {
		total += poolAmount[i]
	}
	out := "gnot: " + strconv.FormatInt(poolGnot, 10) + "\n"
	out += "total: " + strconv.FormatInt(total, 10) + "\n"
	out += "outstanding: " + strconv.FormatInt(outstanding(), 10) + "\n"
	out += "circ: " + strconv.FormatInt(circulating(), 10) + "\n"
	out += "accrued: " + strconv.FormatInt(accrued, 10) + "\n"
	val := int64(0)
	if circulating() > 0 && accrued > 0 {
		val = accrued / circulating()
	}
	out += "value: " + strconv.FormatInt(val, 10) + "\n"
	out += "guide: " + strconv.FormatInt(guideRedeem(), 10) + "\n"
	out += "vault: " + strconv.FormatInt(saved, 10) + "\n"
	out += "full: " + strconv.FormatInt(fullMintCost(), 10) + "\n"
	out += "path: " + strconv.FormatInt(pathNeed(), 10) + "\n"
	out += "band: " + strconv.FormatInt(pathCeiling(), 10) + "\n"
	out += "cushion: " + strconv.FormatInt(cushionGnot(), 10) + "\n"
	out += "keep: " + strconv.FormatInt(poolKeepQuarters(), 10) + "\n"
	out += "coins: " + strconv.Itoa(len(poolSymbol)) + "\n"
	out += "LIST\n"
	for i := 0; i < len(poolSymbol); i++ {
		out += poolSymbol[i] + " " + strconv.FormatInt(poolAmount[i], 10) + " " + coinName(poolSymbol[i]) + "\n"
	}
	return out
}

func mustOwn(caller address, symbol string) *Space {
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	if sp.Creator != caller {
		panic("not your coin")
	}
	return sp
}

func countBook(symbol string) int {
	n := 0
	for i := 0; i < len(book); i++ {
		if book[i].Symbol == symbol {
			n++
		}
	}
	return n
}

func pickAsk(symbol string, skip address) int {
	best := -1
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || book[i].Bid || book[i].Left <= 0 || book[i].Maker == skip {
			continue
		}
		if best < 0 || book[i].Price < book[best].Price || (book[i].Price == book[best].Price && book[i].ID < book[best].ID) {
			best = i
		}
	}
	return best
}

func pickBid(symbol string, skip address) int {
	best := -1
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || !book[i].Bid || book[i].Left <= 0 || book[i].Maker == skip {
			continue
		}
		if best < 0 || book[i].Price > book[best].Price || (book[i].Price == book[best].Price && book[i].ID < book[best].ID) {
			best = i
		}
	}
	return best
}

func cheapestAsk(symbol string) int {
	best := -1
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || book[i].Bid || book[i].Left <= 0 {
			continue
		}
		if best < 0 || book[i].Price < book[best].Price || (book[i].Price == book[best].Price && book[i].ID < book[best].ID) {
			best = i
		}
	}
	return best
}

func richestBid(symbol string) int {
	best := -1
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || !book[i].Bid || book[i].Left <= 0 {
			continue
		}
		if best < 0 || book[i].Price > book[best].Price || (book[i].Price == book[best].Price && book[i].ID < book[best].ID) {
			best = i
		}
	}
	return best
}

func renderBook(symbol string) string {
	bid := int64(0)
	bidN := int64(0)
	ask := int64(0)
	askN := int64(0)
	bi := richestBid(symbol)
	ai := cheapestAsk(symbol)
	if bi >= 0 {
		bid = book[bi].Price
		for i := 0; i < len(book); i++ {
			if book[i].Symbol == symbol && book[i].Bid && book[i].Price == bid {
				bidN += book[i].Left
			}
		}
	}
	if ai >= 0 {
		ask = book[ai].Price
		for i := 0; i < len(book); i++ {
			if book[i].Symbol == symbol && !book[i].Bid && book[i].Price == ask {
				askN += book[i].Left
			}
		}
	}
	out := "BOOK " + strconv.FormatInt(bid, 10) + " " + strconv.FormatInt(bidN, 10) + " " + strconv.FormatInt(ask, 10) + " " + strconv.FormatInt(askN, 10) + "\n"
	for i := 0; i < len(book); i++ {
		if book[i].Symbol != symbol || book[i].Left <= 0 {
			continue
		}
		side := "ask"
		if book[i].Bid {
			side = "bid"
		}
		out += "ORDER " + strconv.FormatInt(book[i].ID, 10) + " " + side + " " + strconv.FormatInt(book[i].Left, 10) + " " + strconv.FormatInt(book[i].Price, 10) + " " + book[i].Maker.String() + " " + book[i].Symbol + "\n"
	}
	return out
}

func mul(a, b int64) int64 {
	if a <= 0 || b <= 0 {
		return 0
	}
	if a > (1<<62)/b {
		panic("bad amount")
	}
	return a * b
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(unsafe.CurrentRealm().Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

func renderFeed(path string) string {
	page := 0
	filter := ""
	if strings.HasPrefix(path, "feed:") {
		rest := path[len("feed:"):]
		colon := strings.Index(rest, ":")
		if colon >= 0 {
			page = feedPage(rest[:colon])
			filter = rest[colon+1:]
		} else {
			page = feedPage(rest)
		}
	}
	want := make([]string, 0)
	if filter != "" {
		parts := strings.Split(filter, ",")
		for i := 0; i < len(parts); i++ {
			symbol := normalizeSymbol(parts[i])
			if validSymbol(symbol) && !feedHas(want, symbol) {
				want = append(want, symbol)
			}
		}
	}
	lines := make([]string, 0)
	for i := 0; i < len(talk); i++ {
		if len(want) > 0 && !feedHas(want, talk[i].From) && (talk[i].About == "" || !feedHas(want, talk[i].About)) {
			continue
		}
		if len(want) == 0 && filter != "" {
			continue
		}
		about := talk[i].About
		if about == "" {
			about = "-"
		}
		lines = append(lines, "say "+talk[i].From+" "+about+" "+strings.Replace(talk[i].Text, "\n", "\\n", -1))
	}
	if len(lines) == 0 {
		return "quiet"
	}
	size := 8
	end := len(lines) - page*size
	if end <= 0 {
		return "end"
	}
	start := end - size
	if start < 0 {
		start = 0
	}
	out := ""
	for i := start; i < end; i++ {
		out += lines[i] + "\n"
	}
	return out
}

func feedPage(s string) int {
	if s == "" {
		return 0
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0
		}
		n = n*10 + int(s[i]-'0')
		if n > 500 {
			return 500
		}
	}
	return n
}

func feedHas(list []string, symbol string) bool {
	for i := 0; i < len(list); i++ {
		if list[i] == symbol {
			return true
		}
	}
	return false
}

func renderPage(symbol string) string {
	return renderBook(symbol)
}

func ownSymbol(caller address) string {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == caller {
			return spaces[i].Symbol
		}
	}
	panic("mint a coin first")
}

func renderWallet(symbol string) string {
	sp := find(symbol)
	if sp == nil {
		return "wallet:\n"
	}
	out := "wallet:\n"
	for i := 0; i < len(books); i++ {
		amt := books[i].Token.BalanceOf(sp.Creator)
		if amt <= 0 {
			continue
		}
		out += strconv.FormatInt(amt, 10) + " " + books[i].Symbol + "\n"
	}
	out += "pool_coins: " + strconv.Itoa(len(poolSymbol)) + "\n"
	out += "pool_gnot: " + strconv.FormatInt(poolGnot, 10) + "\n"
	return out
}

func find(symbol string) *Space {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Symbol == symbol {
			return &spaces[i]
		}
	}
	return nil
}

func taken(symbol string) bool {
	return find(symbol) != nil
}

func normalizeSymbol(symbol string) string {
	return strings.ToUpper(strings.TrimSpace(symbol))
}

func validSymbol(symbol string) bool {
	if len(symbol) < minSymbol || len(symbol) > maxSymbol {
		return false
	}
	for i := 0; i < len(symbol); i++ {
		c := symbol[i]
		if c < 'A' || c > 'Z' {
			if c < '0' || c > '9' {
				return false
			}
		}
	}
	return true
}

