package troll

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"
)

const (
	templateID = "creatorcoin/v1"
	realmPath  = "gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/troll"
	supply     = int64(21000)
	decimals   = 0
	maxName     = 32
	maxCoinName = 16
	minSymbol  = 2
	maxSymbol  = 6
	maxArt     = 4000
	maxArtLine = 80
	mintFee    = int64(11000000)
	poorFee    = int64(400000)
	poorCoins  = int64(7)
	bagFee     = int64(1000000)
	basket     = int64(200)
	otherGrant = int64(100)
	maxPicks   = 10
	maxOthers  = 8
	cohort     = 9
	maxContent = 8
	maxPosts   = 40
	maxLine    = 240
	maxMail    = 30
	maxBook    = 40
	frameRows  = 80
	frameCols  = 100
	// Buy and sell limits move in steps of 0.1 gnot.
	priceStep = int64(100000)
	// One "year" of the growth path. 1000 blocks is for gnodev.
	// A one-second chain year is 31536000 blocks. Change this before onyx.
	yearBlocks = int64(1000)
)

type Space struct {
	Creator  address
	Name     string
	Handle   string
	CoinName string
	Symbol   string
	Art      string
	Skin     string
	Height   int64
}

var spaces []Space

type Member struct {
	Symbol string
	Held   []string
	Amount []int64
}

var members []Member
var poolSymbol []string
var poolAmount []int64

type Balance struct {
	Owner  address
	Symbol string
	Amount int64
}

var balances []Balance

type grant struct {
	Symbol  string
	Owner   address
	Spender address
	Amount  int64
}

var allowances []grant

type grc struct {
	Symbol string
	Name   string
	Supply int64
}

var minted []grc
var poolGnot int64
var pathHeight int64
var accrued int64
var saved int64
var bonusTotal int64
var coinBonus []int64
var coinOut []int64
var burnedAmt []int64

type Bag struct {
	Owner address
	Slots int
}

var bags []Bag

type Note struct {
	Symbol string
	Text   string
}

type Mark struct {
	Symbol string
	Row    int
	Col    int
	Text   string
}

type Board struct {
	Symbol string
	Open   bool
	Price  int64
}

type Message struct {
	Symbol string
	Author address
	Text   string
}

type Stall struct {
	Symbol string
	Coin   int64
	Gnot   int64
}

var notes []Note
var sheet []Mark
var boards []Board
var posts []Message
var stalls []Stall

type Mailbox struct {
	Symbol string
	Public string
	Locked string
}

type Letter struct {
	To     string
	From   string
	Sender string
	Body   string
	Paid   bool
}

var mailboxes []Mailbox
var letters []Letter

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

func Setup(cur realm, name, handle, coinName, symbol, art, want, public, locked, skin string) {
	openSpace(name, handle, coinName, symbol, art, want, public, locked, skin, false)
}

func Join(cur realm, name, handle, coinName, symbol, art, want, public, locked, skin string) {
	openSpace(name, handle, coinName, symbol, art, want, public, locked, skin, true)
}

func openSpace(name, handle, coinName, symbol, art, want, public, locked, skin string, poor bool) {
	caller := runtime.OriginCaller()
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
	handle = cleanHandle(handle)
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
		Handle:   handle,
		CoinName: coinName,
		Symbol:   symbol,
		Art:      art,
		Skin:     storedSkin(skin),
		Height:   runtime.ChainHeight(),
	})
	public = cleanB64(public, 43, 44)
	locked = cleanB64(locked, 80, 200)
	mailboxes = append(mailboxes, Mailbox{symbol, public, locked})
	joinPool(symbol, want, caller, poor)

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
	if sp.Handle != "" {
		out += "x: " + sp.Handle + "\n"
	}
	out += "creator: " + sp.Creator.String() + "\n"
	out += "grc20: " + tokenID(sp.Symbol) + "\n"
	skin := ""
	ink := ""
	skin, ink = unpackSkin(sp.Skin)
	if sp.Skin == "" && strings.Contains(sp.Art, "very coin") {
		skin = "dog"
		ink = cleanInk("", skin)
	}
	out += "skin: " + skin + "\n"
	out += "ink: " + ink + "\n"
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

func ugnotSent() int64 {
	sent := banker.OriginSend()
	got := int64(0)
	for i := 0; i < len(sent); i++ {
		if sent[i].Denom == "ugnot" {
			got += sent[i].Amount
		}
	}
	return got
}

func joinPool(symbol, want string, caller address, poor bool) {
	poolSymbol = append(poolSymbol, symbol)
	poolAmount = append(poolAmount, supply)
	coinBonus = append(coinBonus, 0)
	coinOut = append(coinOut, 0)
	burnedAmt = append(burnedAmt, 0)
	if pathHeight == 0 {
		pathHeight = runtime.ChainHeight()
	}
	mintGRC(symbol)
	if poor {
		if poolBalance(symbol) < poorCoins {
			panic("pool short")
		}
		withdraw(symbol, poorCoins)
		members = append(members, Member{Symbol: symbol, Held: []string{symbol}, Amount: []int64{poorCoins}})
		credit(caller, symbol, poorCoins)
		return
	}
	_ = want
	held, amts := planBasket(symbol)
	if kindsHeld(caller)+newKinds(caller, held) > slotsOf(caller) {
		panic("wallet full")
	}
	for i := 0; i < len(held); i++ {
		withdraw(held[i], amts[i])
	}
	members = append(members, Member{
		Symbol: symbol,
		Held:   held,
		Amount: amts,
	})
	for i := 0; i < len(held); i++ {
		credit(caller, held[i], amts[i])
	}
}

func Buy(cur realm, symbol string, amount int64) {
	caller := runtime.OriginCaller()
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
	if balanceOf(caller, symbol) == 0 && kindsHeld(caller) >= slotsOf(caller) {
		panic("wallet full")
	}
	settleBuy(symbol, have, amount)
	withdraw(symbol, amount)
	credit(caller, symbol, amount)
	if sent > cost {
		pay(caller, sent-cost)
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
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if poolIndex(symbol) < 0 {
		panic("unknown coin")
	}
	if amount <= 0 || balanceOf(caller, symbol) < amount {
		panic("not enough coins")
	}
	fundGuide()
	payout := quoteSellCoin(symbol, amount)
	b := banker.NewBanker(banker.BankerTypeRealmSend)
	realmAddr := runtime.CurrentRealm().Address()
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
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	i := poolIndex(symbol)
	if i < 0 {
		panic("unknown coin")
	}
	if amount <= 0 || balanceOf(caller, symbol) < amount {
		panic("not enough coins")
	}
	setBalance(caller, symbol, balanceOf(caller, symbol)-amount)
	burnedAmt[i] += amount
	chain.Emit(
		"Burn",
		"symbol", symbol,
		"amount", strconv.FormatInt(amount, 10),
		"by", caller.String(),
	)
}

func Send(cur realm, symbol, to string, amount int64) {
	caller := runtime.OriginCaller()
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
	caller := runtime.OriginCaller()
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
	b := banker.NewBanker(banker.BankerTypeRealmSend)
	realmAddr := runtime.CurrentRealm().Address()
	if coinAmount(b.GetCoins(realmAddr), "ugnot") < payout {
		panic("pool cannot pay")
	}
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

func AddContent(cur realm, symbol, text string) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	text = cleanLine(text)
	if countNotes(symbol) >= maxContent {
		panic("content full")
	}
	notes = append(notes, Note{symbol, text})
}

func DropContent(cur realm, symbol string, index int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	seen := int64(0)
	for i := 0; i < len(notes); i++ {
		if notes[i].Symbol != symbol {
			continue
		}
		if seen == index {
			notes = append(notes[:i], notes[i+1:]...)
			return
		}
		seen++
	}
	panic("no such line")
}

func SetLines(cur realm, symbol, patch string) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	patch = expandBreaks(patch)
	if strings.TrimSpace(patch) == "" {
		panic("nothing to write")
	}
	recs := strings.Split(patch, "\n")
	wrote := 0
	for i := 0; i < len(recs); i++ {
		if recs[i] == "" {
			continue
		}
		row, col, text, drop := parseMark(recs[i])
		if drop {
			dropMark(symbol, row)
		} else {
			putMark(symbol, row, col, text)
		}
		wrote++
	}
	if wrote == 0 {
		panic("nothing to write")
	}
}

func SetArt(cur realm, symbol, art string) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	sp.Art = cleanArt(art)
	clearSheet(symbol)
}

func clearSheet(symbol string) {
	var kept []Mark
	for i := 0; i < len(sheet); i++ {
		if sheet[i].Symbol != symbol {
			kept = append(kept, sheet[i])
		}
	}
	sheet = kept
}

func parseMark(rec string) (int, int, string, bool) {
	colon := strings.Index(rec, ":")
	if colon <= 0 {
		panic("bad line")
	}
	head := rec[:colon]
	text := rec[colon+1:]
	rowPart := head
	col := 0
	at := strings.Index(head, "@")
	if at >= 0 {
		rowPart = head[:at]
		col = atoi(head[at+1:])
	}
	row := atoi(rowPart)
	if row < 1 || row > frameRows || col < 0 || col >= frameCols {
		panic("bad line")
	}
	if text == "" {
		return row, col, "", true
	}
	text = cleanCell(text)
	if col+len(text) > frameCols {
		panic("line too wide")
	}
	return row, col, text, false
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		panic("bad line")
	}
	return n
}

func cleanCell(text string) string {
	for i := 0; i < len(text); i++ {
		c := text[i]
		if c < 32 || c > 126 {
			panic("plain text only")
		}
	}
	if text == "" || len(text) > frameCols {
		panic("bad line")
	}
	return text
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

func putMark(symbol string, row, col int, text string) {
	for i := 0; i < len(sheet); i++ {
		if sheet[i].Symbol == symbol && sheet[i].Row == row {
			sheet[i].Col = col
			sheet[i].Text = text
			return
		}
	}
	sheet = append(sheet, Mark{symbol, row, col, text})
}

func dropMark(symbol string, row int) {
	for i := 0; i < len(sheet); i++ {
		if sheet[i].Symbol == symbol && sheet[i].Row == row {
			sheet = append(sheet[:i], sheet[i+1:]...)
			return
		}
	}
}

func SetBoard(cur realm, symbol string, open int64, price int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	if open != 0 && open != 1 {
		panic("board is 0 or 1")
	}
	if price < 0 || (open == 1 && price < 1) {
		panic("bad price")
	}
	on := open == 1
	for i := 0; i < len(boards); i++ {
		if boards[i].Symbol == symbol {
			boards[i].Open = on
			boards[i].Price = price
			return
		}
	}
	boards = append(boards, Board{symbol, on, price})
}

func Post(cur realm, symbol, text string) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	text = cleanLine(text)
	if sp.Creator == caller {
		if countNotes(symbol) >= maxContent {
			panic("board full")
		}
		notes = append(notes, Note{symbol, text})
		chain.Emit("Write", "symbol", symbol, "by", "owner")
		return
	}
	if balanceOf(caller, symbol) < 1 {
		panic("need one coin")
	}
	if countPosts(symbol) >= maxPosts {
		panic("board full")
	}
	debit(caller, symbol, 1)
	credit(sp.Creator, symbol, 1)
	posts = append(posts, Message{symbol, caller, text})
	chain.Emit("Write", "symbol", symbol, "paid", "1", "by", caller.String())
}

func SetMailbox(cur realm, public, locked string) {
	caller := runtime.OriginCaller()
	symbol := ownSymbol(caller)
	public = cleanB64(public, 43, 44)
	locked = cleanB64(locked, 80, 200)
	for i := 0; i < len(mailboxes); i++ {
		if mailboxes[i].Symbol == symbol {
			mailboxes[i].Public = public
			mailboxes[i].Locked = locked
			return
		}
	}
	mailboxes = append(mailboxes, Mailbox{symbol, public, locked})
}

func PostMail(cur realm, to, body string) {
	caller := runtime.OriginCaller()
	from := ownSymbol(caller)
	to = normalizeSymbol(to)
	if to == from {
		panic("not to yourself")
	}
	if find(to) == nil {
		panic("unknown coin")
	}
	mine := mailboxOf(from)
	if mine == nil || mailboxOf(to) == nil {
		panic("no mailbox")
	}
	body = cleanB64(body, 40, 1200)
	if countMail(to) >= maxMail {
		panic("mailbox full")
	}
	if balanceOf(caller, to) < 1 {
		panic("need one of their coins")
	}
	hold(caller, to, 1)
	letters = append(letters, Letter{to, from, mine.Public, body, false})
}

func OpenMail(cur realm) {
	caller := runtime.OriginCaller()
	mine := ownSymbol(caller)
	n := int64(0)
	for i := 0; i < len(letters); i++ {
		if letters[i].To == mine && !letters[i].Paid {
			letters[i].Paid = true
			n++
		}
	}
	if n == 0 {
		panic("nothing to claim")
	}
	release(caller, mine, n)
	chain.Emit("OpenMail", "symbol", mine, "coins", strconv.FormatInt(n, 10))
}

func Ask(cur realm, symbol string, coins, price int64) {
	caller := runtime.OriginCaller()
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
	caller := runtime.OriginCaller()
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
		pay(caller, sent-cost)
	}
	chain.Emit("Bid", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func DropOrder(cur realm, id int64) {
	caller := runtime.OriginCaller()
	for i := 0; i < len(book); i++ {
		if book[i].ID != id {
			continue
		}
		if book[i].Maker != caller {
			panic("not your order")
		}
		if book[i].Bid {
			pay(caller, book[i].Lock)
		} else if book[i].Left > 0 {
			release(caller, book[i].Symbol, book[i].Left)
		}
		book = append(book[:i], book[i+1:]...)
		return
	}
	panic("no such order")
}

func BuyBook(cur realm, symbol string, coins, price int64) {
	caller := runtime.OriginCaller()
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
		pay(book[idx].Maker, cost)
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
		pay(caller, sent-spent-lock)
	}
	chain.Emit("BuyBook", "symbol", symbol, "coins", strconv.FormatInt(coins, 10), "price", strconv.FormatInt(price, 10))
}

func SellBook(cur realm, symbol string, coins, price int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if coins <= 0 || price <= 0 || balanceOf(caller, symbol) < coins {
		panic("not enough coins")
	}
	mustTick(price)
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
			givePool(caller, symbol, left)
			left = 0
			break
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
		pay(caller, cost)
		book[idx].Lock -= cost
		book[idx].Left -= room
		left -= room
		if book[idx].Left == 0 {
			if book[idx].Lock > 0 {
				pay(book[idx].Maker, book[idx].Lock)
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

func OpenStall(cur realm, symbol string, coins int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	if stallOf(symbol) != nil {
		panic("stall exists")
	}
	if coins <= 0 || balanceOf(caller, symbol) < coins {
		panic("not enough coins")
	}
	sent := ugnotSent()
	if sent <= 0 {
		panic("send gnot")
	}
	debit(caller, symbol, coins)
	stalls = append(stalls, Stall{symbol, coins, sent})
}

func BuyStall(cur realm, symbol string, coins int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	st := stallOf(symbol)
	if st == nil {
		panic("no stall")
	}
	if balanceOf(caller, symbol) == 0 && kindsHeld(caller) >= slotsOf(caller) {
		panic("wallet full")
	}
	cost := stallBuyCost(st.Coin, st.Gnot, coins)
	sent := ugnotSent()
	if sent < cost {
		panic("not enough gnot")
	}
	st.Coin -= coins
	st.Gnot += cost
	credit(caller, symbol, coins)
	if sent > cost {
		pay(caller, sent-cost)
	}
}

func SellStall(cur realm, symbol string, coins int64) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	st := stallOf(symbol)
	if st == nil {
		panic("no stall")
	}
	if coins <= 0 || balanceOf(caller, symbol) < coins {
		panic("not enough coins")
	}
	payout := stallSellPayout(st.Coin, st.Gnot, coins)
	debit(caller, symbol, coins)
	st.Coin += coins
	st.Gnot -= payout
	pay(caller, payout)
}

func CloseStall(cur realm, symbol string) {
	caller := runtime.OriginCaller()
	symbol = normalizeSymbol(symbol)
	mustOwn(caller, symbol)
	st := stallOf(symbol)
	if st == nil {
		panic("no stall")
	}
	if st.Coin > 0 && balanceOf(caller, symbol) == 0 && kindsHeld(caller) >= slotsOf(caller) {
		panic("wallet full")
	}
	coins := st.Coin
	gnot := st.Gnot
	for i := 0; i < len(stalls); i++ {
		if stalls[i].Symbol == symbol {
			stalls = append(stalls[:i], stalls[i+1:]...)
			break
		}
	}
	if coins > 0 {
		credit(caller, symbol, coins)
	}
	if gnot > 0 {
		pay(caller, gnot)
	}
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
	vault := runtime.CurrentRealm().Address()
	total := int64(0)
	for i := 0; i < len(balances); i++ {
		if balances[i].Amount > 0 && balances[i].Owner != vault {
			total += balances[i].Amount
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
	passed := int64(0)
	steps := int64(0)
	length := int64(1000)
	pi := int64(3141)
	guideMax := int64(31410000)
	for steps < 40 {
		if y < passed+length {
			return steps
		}
		passed += length
		steps++
		if length >= guideMax {
			return steps + (y-passed)/guideMax
		}
		next := length * pi / 1000
		if next <= length || next > guideMax {
			length = guideMax
		} else {
			length = next
		}
	}
	return steps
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
	y := runtime.ChainHeight() - pathHeight
	if y < 0 {
		y = 0
	}
	need := back * 20 * y / (100 * yearBlocks)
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
	y := runtime.ChainHeight() - pathHeight
	if y < 0 {
		y = 0
	}
	return backingGnot() * 20 * y / (100 * yearBlocks)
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

func givePool(caller address, symbol string, n int64) {
	fundGuide()
	payout := quoteSellCoin(symbol, n)
	b := banker.NewBanker(banker.BankerTypeRealmSend)
	realmAddr := runtime.CurrentRealm().Address()
	if coinAmount(b.GetCoins(realmAddr), "ugnot") < payout {
		panic("pool cannot pay")
	}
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
	move(symbol, runtime.CurrentRealm().Address(), owner, amount)
	noteOut(symbol, amount)
}

func debit(owner address, symbol string, amount int64) {
	if amount <= 0 {
		return
	}
	move(symbol, owner, runtime.CurrentRealm().Address(), amount)
	noteOut(symbol, -amount)
}

func hold(owner address, symbol string, amount int64) {
	have := balanceOf(owner, symbol)
	if amount <= 0 || have < amount {
		panic("not enough coins")
	}
	setBalance(owner, symbol, have-amount)
}

func release(owner address, symbol string, amount int64) {
	if amount <= 0 {
		return
	}
	setBalance(owner, symbol, balanceOf(owner, symbol)+amount)
}

func balanceOf(owner address, symbol string) int64 {
	for i := 0; i < len(balances); i++ {
		if balances[i].Owner == owner && balances[i].Symbol == symbol {
			return balances[i].Amount
		}
	}
	return 0
}

func setBalance(owner address, symbol string, amount int64) {
	for i := 0; i < len(balances); i++ {
		if balances[i].Owner == owner && balances[i].Symbol == symbol {
			balances[i].Amount = amount
			return
		}
	}
	balances = append(balances, Balance{owner, symbol, amount})
}

func move(symbol string, from, to address, amount int64) {
	if amount <= 0 {
		panic("bad amount")
	}
	if from == to {
		return
	}
	have := balanceOf(from, symbol)
	if have < amount {
		panic("not enough coins")
	}
	setBalance(from, symbol, have-amount)
	setBalance(to, symbol, balanceOf(to, symbol)+amount)
}

func tokenID(symbol string) string {
	return realmPath + "." + symbol
}

func mintGRC(symbol string) {
	for i := 0; i < len(minted); i++ {
		if minted[i].Symbol == symbol {
			panic("already minted")
		}
	}
	name := symbol
	sp := find(symbol)
	if sp != nil && sp.CoinName != "" {
		name = sp.CoinName
	}
	minted = append(minted, grc{symbol, name, supply})
	vault := runtime.CurrentRealm().Address()
	setBalance(vault, symbol, supply)
	chain.Emit(
		"Transfer",
		"token", tokenID(symbol),
		"from", "",
		"to", vault.String(),
		"value", strconv.FormatInt(supply, 10),
	)
}

func Transfer(cur realm, symbol string, to address, amount int64) {
	symbol = normalizeSymbol(symbol)
	from := runtime.OriginCaller()
	vault := runtime.CurrentRealm().Address()
	if from == vault || to == vault {
		panic("use the pool")
	}
	move(symbol, from, to, amount)
	chain.Emit(
		"Transfer",
		"token", tokenID(symbol),
		"from", from.String(),
		"to", to.String(),
		"value", strconv.FormatInt(amount, 10),
	)
}

func Approve(cur realm, symbol string, spender address, amount int64) {
	symbol = normalizeSymbol(symbol)
	if amount < 0 {
		panic("bad amount")
	}
	owner := runtime.OriginCaller()
	for i := 0; i < len(allowances); i++ {
		if allowances[i].Symbol == symbol && allowances[i].Owner == owner && allowances[i].Spender == spender {
			allowances[i].Amount = amount
			chain.Emit("Approval", "token", tokenID(symbol), "owner", owner.String(), "spender", spender.String(), "value", strconv.FormatInt(amount, 10))
			return
		}
	}
	allowances = append(allowances, grant{symbol, owner, spender, amount})
	chain.Emit("Approval", "token", tokenID(symbol), "owner", owner.String(), "spender", spender.String(), "value", strconv.FormatInt(amount, 10))
}

func TransferFrom(cur realm, symbol string, from, to address, amount int64) {
	symbol = normalizeSymbol(symbol)
	spender := runtime.OriginCaller()
	vault := runtime.CurrentRealm().Address()
	if from == vault || to == vault {
		panic("use the pool")
	}
	allowed := int64(0)
	slot := -1
	for i := 0; i < len(allowances); i++ {
		if allowances[i].Symbol == symbol && allowances[i].Owner == from && allowances[i].Spender == spender {
			allowed = allowances[i].Amount
			slot = i
			break
		}
	}
	if slot < 0 || allowed < amount {
		panic("not allowed")
	}
	allowances[slot].Amount = allowed - amount
	move(symbol, from, to, amount)
	chain.Emit(
		"Transfer",
		"token", tokenID(symbol),
		"from", from.String(),
		"to", to.String(),
		"value", strconv.FormatInt(amount, 10),
	)
}

func BalanceOf(symbol string, owner address) int64 {
	return balanceOf(owner, normalizeSymbol(symbol))
}

func TotalSupply(symbol string) int64 {
	symbol = normalizeSymbol(symbol)
	for i := 0; i < len(minted); i++ {
		if minted[i].Symbol == symbol {
			return minted[i].Supply
		}
	}
	return 0
}

func Allowance(symbol string, owner, spender address) int64 {
	symbol = normalizeSymbol(symbol)
	for i := 0; i < len(allowances); i++ {
		if allowances[i].Symbol == symbol && allowances[i].Owner == owner && allowances[i].Spender == spender {
			return allowances[i].Amount
		}
	}
	return 0
}

func mintedBy(caller address) bool {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == caller {
			return true
		}
	}
	return false
}

func slotsOf(owner address) int {
	for i := 0; i < len(bags); i++ {
		if bags[i].Owner == owner {
			return bags[i].Slots
		}
	}
	return maxPicks
}

func kindsHeld(owner address) int {
	n := 0
	for i := 0; i < len(balances); i++ {
		if balances[i].Owner == owner && balances[i].Amount > 0 {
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
	for i := 0; i < len(balances); i++ {
		if balances[i].Owner == owner && balances[i].Amount > 0 {
			lines = append(lines, bagLine{balances[i].Symbol, balances[i].Amount})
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

func newKinds(owner address, picks []string) int {
	n := 0
	seen := make([]string, 0)
	for i := 0; i < len(picks); i++ {
		if indexOf(seen, picks[i]) >= 0 {
			continue
		}
		seen = append(seen, picks[i])
		if balanceOf(owner, picks[i]) == 0 {
			n++
		}
	}
	return n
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
	capPrice := fullMintCost() / 2
	ids := make([]int, 0)
	price := make([]int64, 0)
	for i := start; i < n; i++ {
		if i == ownAt || poolAmount[i] < 1 {
			continue
		}
		p := valueAt(i, guide)
		if p <= 0 || p > capPrice {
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
	raw := make([]int64, len(ids))
	got := int64(0)
	if len(ids) > 0 {
		left := otherGrant * guide
		for i := 0; i < len(ids); i++ {
			if price[i] <= left && poolAmount[ids[i]] > 0 {
				raw[i] = 1
				left -= price[i]
				got++
			}
		}
		cheap := len(ids) - 1
		room := poolAmount[ids[cheap]] - raw[cheap]
		if price[cheap] > 0 && room > 0 && left >= price[cheap] {
			n := left / price[cheap]
			if n > room {
				n = room
			}
			raw[cheap] += n
			got += n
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

func scarcestOthers(own string) []string {
	list := make([]string, 0)
	for i := 0; i < len(poolSymbol); i++ {
		if poolSymbol[i] != own {
			list = append(list, poolSymbol[i])
		}
	}
	n := len(list)
	if n == 0 {
		return list
	}
	for i := 1; i < n; i++ {
		j := i
		for j > 0 && scarcer(list[j], list[j-1]) {
			list[j], list[j-1] = list[j-1], list[j]
			j--
		}
	}
	if n <= maxOthers {
		return list
	}
	groups := (n + maxOthers - 1) / maxOthers
	buckets := make([][]string, groups)
	for i := 0; i < n; i++ {
		cycle := groups * 2
		pos := i % cycle
		g := pos
		if pos >= groups {
			g = cycle - 1 - pos
		}
		buckets[g] = append(buckets[g], list[i])
	}
	best := 0
	bestSum := int64(-1)
	for g := 0; g < groups; g++ {
		sum := int64(0)
		for i := 0; i < len(buckets[g]); i++ {
			sum += poolBalance(buckets[g][i])
		}
		name := ""
		if len(buckets[g]) > 0 {
			name = buckets[g][0]
		}
		bestName := ""
		if len(buckets[best]) > 0 {
			bestName = buckets[best][0]
		}
		if bestSum < 0 || sum < bestSum || (sum == bestSum && name < bestName) {
			best = g
			bestSum = sum
		}
	}
	return buckets[best]
}

func scarcer(a, b string) bool {
	ba := poolBalance(a)
	bb := poolBalance(b)
	if ba != bb {
		return ba < bb
	}
	return a < b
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

func subsetStep(n int) int {
	overlap := 5
	if n < 15 {
		overlap = 9 - (n - 11)
	}
	if overlap < 1 {
		overlap = 1
	}
	if overlap > 9 {
		overlap = 9
	}
	return maxPicks - overlap
}

func subsetStarts(n int) []int {
	starts := make([]int, 0)
	if n <= maxPicks {
		starts = append(starts, 0)
		return starts
	}
	step := subsetStep(n)
	last := n - maxPicks
	for s := 0; s <= last; s += step {
		starts = append(starts, s)
	}
	if starts[len(starts)-1] != last {
		starts = append(starts, last)
	}
	return starts
}

func subsetAt(start int) []string {
	n := len(poolSymbol)
	size := maxPicks
	if n < size {
		size = n
	}
	out := make([]string, size)
	for i := 0; i < size; i++ {
		out[i] = poolSymbol[start+i]
	}
	return out
}

func indexOf(list []string, symbol string) int {
	for i := 0; i < len(list); i++ {
		if list[i] == symbol {
			return i
		}
	}
	return -1
}

func choosePicks(own, want string) []string {
	n := len(poolSymbol)
	if n <= maxPicks {
		return subsetAt(0)
	}
	starts := subsetStarts(n)
	start := starts[len(starts)-1]
	if want != "" {
		found := -1
		for i := 0; i < len(starts); i++ {
			if indexOf(subsetAt(starts[i]), want) >= 0 {
				found = starts[i]
				break
			}
		}
		if found < 0 {
			panic("wanted coin is not in the pool")
		}
		start = found
	}
	picks := subsetAt(start)
	if indexOf(picks, own) < 0 {
		for i := 0; i < len(picks); i++ {
			if picks[i] != want {
				picks[i] = own
				break
			}
		}
	}
	return picks
}

func cleanSkin(skin string) string {
	skin = strings.ToLower(strings.TrimSpace(skin))
	if i := strings.Index(skin, "|"); i >= 0 {
		skin = skin[:i]
	}
	if skin == "pink" || skin == "doge" || skin == "dog" || skin == "nisseland" || skin == "nisse" || skin == "akira" {
		return skin
	}
	return "nisse"
}

func inkChoices(skin string) string {
	if skin == "pink" {
		return "#ff69b4 #ffb6c1 #ff8dc7 #e05090"
	}
	if skin == "dog" || skin == "doge" {
		return "#fdcb6e #ffeaa7 #f0b429 #fff6d8"
	}
	if skin == "nisseland" {
		return "#e7d3a1 #c9a36a #efe6d2 #d4a054"
	}
	return "#6ab0ff #9ec9ff #d6ecff #4c8fe0"
}

func cleanInk(ink, skin string) string {
	choices := inkChoices(skin)
	ink = strings.ToLower(strings.TrimSpace(ink))
	if ink != "" && strings.Contains(" "+choices+" ", " "+ink+" ") {
		return ink
	}
	return choices[:7]
}

func storedSkin(raw string) string {
	raw = strings.TrimSpace(raw)
	name := raw
	ink := ""
	if i := strings.Index(raw, "|"); i >= 0 {
		name = raw[:i]
		ink = raw[i+1:]
	}
	name = cleanSkin(name)
	return name + "|" + cleanInk(ink, name)
}

func unpackSkin(raw string) (string, string) {
	packed := storedSkin(raw)
	i := strings.Index(packed, "|")
	return packed[:i], packed[i+1:]
}

func coinName(symbol string) string {
	sp := find(symbol)
	if sp == nil || sp.Name == "" {
		return symbol
	}
	return sp.Name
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
		for i := 0; i < len(balances); i++ {
			if sameAddr(balances[i].Owner, raw) {
				who = balances[i].Owner
				foundWho = true
				break
			}
		}
	}
	out += strconv.Itoa(n) + "\n"
	slots := maxPicks
	held := 0
	if foundWho {
		slots = slotsOf(who)
		held = kindsHeld(who)
	}
	out += "slots: " + strconv.Itoa(slots) + "\n"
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
	total := int64(0)
	for i := 0; i < len(poolAmount); i++ {
		total += poolAmount[i]
	}
	starts := subsetStarts(len(poolSymbol))
	focusStart := -1
	if focus != "" {
		for i := 0; i < len(starts); i++ {
			if indexOf(subsetAt(starts[i]), focus) >= 0 {
				focusStart = starts[i]
				break
			}
		}
		if focusStart < 0 {
			return "unknown symbol"
		}
	} else if len(starts) > 0 {
		focusStart = starts[len(starts)-1]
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
	out += "subsets: " + strconv.Itoa(len(starts)) + "\n"
	out += "focus: " + strconv.Itoa(focusStart) + "\n"
	out += "LIST\n"
	for i := 0; i < len(poolSymbol); i++ {
		out += poolSymbol[i] + " " + strconv.FormatInt(poolAmount[i], 10) + " " + coinName(poolSymbol[i]) + "\n"
	}
	out += "WINDOW\n"
	if focusStart >= 0 {
		window := subsetAt(focusStart)
		for i := 0; i < len(window); i++ {
			out += window[i] + " " + strconv.FormatInt(poolBalance(window[i]), 10) + " " + coinName(window[i]) + "\n"
		}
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

func cleanLine(text string) string {
	out := make([]byte, 0, len(text))
	for i := 0; i < len(text); i++ {
		c := text[i]
		if c == '\n' || c == '\r' || c == '\t' {
			out = append(out, ' ')
			continue
		}
		if c < 32 || c > 126 {
			panic("plain text only")
		}
		out = append(out, c)
	}
	text = strings.TrimSpace(string(out))
	if text == "" || len(text) > maxLine {
		panic("bad content")
	}
	return text
}

func countNotes(symbol string) int {
	n := 0
	for i := 0; i < len(notes); i++ {
		if notes[i].Symbol == symbol {
			n++
		}
	}
	return n
}

func countPosts(symbol string) int {
	n := 0
	for i := 0; i < len(posts); i++ {
		if posts[i].Symbol == symbol {
			n++
		}
	}
	return n
}

func boardOf(symbol string) *Board {
	for i := 0; i < len(boards); i++ {
		if boards[i].Symbol == symbol {
			return &boards[i]
		}
	}
	return nil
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

func stallOf(symbol string) *Stall {
	for i := 0; i < len(stalls); i++ {
		if stalls[i].Symbol == symbol {
			return &stalls[i]
		}
	}
	return nil
}

func pay(to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend)
	b.SendCoins(runtime.CurrentRealm().Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

func product(a, b int64) int64 {
	if a <= 0 || b <= 0 {
		panic("bad amount")
	}
	if a > (1<<62)/b {
		panic("amount too big")
	}
	return a * b
}

func stallBuyCost(coin, gnot, want int64) int64 {
	if want <= 0 || want >= coin {
		panic("bad amount")
	}
	left := coin - want
	k := product(coin, gnot)
	newG := (k + left - 1) / left
	cost := newG - gnot
	if cost <= 0 {
		panic("amount too small")
	}
	return cost
}

func stallSellPayout(coin, gnot, give int64) int64 {
	if give <= 0 {
		panic("bad amount")
	}
	k := product(coin, gnot)
	newCoin := coin + give
	newG := k / newCoin
	if newG <= 0 || newG >= gnot {
		panic("amount too small")
	}
	return gnot - newG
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
	for i := 0; i < len(notes); i++ {
		if feedHas(want, notes[i].Symbol) {
			lines = append(lines, "note "+notes[i].Symbol+" "+notes[i].Text)
		}
	}
	for i := 0; i < len(posts); i++ {
		if feedHas(want, posts[i].Symbol) {
			lines = append(lines, "post "+posts[i].Symbol+" "+posts[i].Author.String()+" "+posts[i].Text)
		}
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
	out := "FRAME " + strconv.Itoa(frameRows) + " " + strconv.Itoa(frameCols) + "\n"
	for row := 1; row <= frameRows; row++ {
		for i := 0; i < len(sheet); i++ {
			if sheet[i].Symbol == symbol && sheet[i].Row == row {
				out += "at " + strconv.Itoa(row) + " " + strconv.Itoa(sheet[i].Col) + " " + sheet[i].Text + "\n"
			}
		}
	}
	out += "CONTENT\n"
	for i := 0; i < len(notes); i++ {
		if notes[i].Symbol == symbol {
			out += "line " + notes[i].Text + "\n"
		}
	}
	open := 0
	price := int64(1)
	b := boardOf(symbol)
	if b != nil {
		if b.Open {
			open = 1
		}
		price = b.Price
	}
	out += "BOARD " + strconv.Itoa(open) + " " + strconv.FormatInt(price, 10) + "\n"
	for i := 0; i < len(posts); i++ {
		if posts[i].Symbol == symbol {
			out += "post " + posts[i].Author.String() + " " + posts[i].Text + "\n"
		}
	}
	coin := int64(0)
	gnot := int64(0)
	st := stallOf(symbol)
	if st != nil {
		coin = st.Coin
		gnot = st.Gnot
	}
	out += renderBook(symbol)
	out += "STALL " + strconv.FormatInt(coin, 10) + " " + strconv.FormatInt(gnot, 10) + "\n"
	out += renderMail(symbol)
	return out
}

func ownSymbol(caller address) string {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == caller {
			return spaces[i].Symbol
		}
	}
	panic("mint a coin first")
}

func cleanB64(text string, min, max int) string {
	text = strings.TrimSpace(text)
	if len(text) < min || len(text) > max {
		panic("bad mailbox")
	}
	for i := 0; i < len(text); i++ {
		c := text[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/' || c == '='
		if !ok {
			panic("bad mailbox")
		}
	}
	return text
}

func mailboxOf(symbol string) *Mailbox {
	for i := 0; i < len(mailboxes); i++ {
		if mailboxes[i].Symbol == symbol {
			return &mailboxes[i]
		}
	}
	return nil
}

func paidBit(paid bool) string {
	if paid {
		return "1"
	}
	return "0"
}

func countMail(symbol string) int {
	n := 0
	for i := 0; i < len(letters); i++ {
		if letters[i].To == symbol {
			n++
		}
	}
	return n
}

func renderMail(symbol string) string {
	out := ""
	box := mailboxOf(symbol)
	if box == nil {
		out += "MAIL\n"
		out += "LOCK\n"
	} else {
		out += "MAIL " + box.Public + "\n"
		out += "LOCK " + box.Locked + "\n"
	}
	out += "INBOX\n"
	for i := 0; i < len(letters); i++ {
		if letters[i].To == symbol {
			out += "letter " + letters[i].From + " " + letters[i].Sender + " " + letters[i].Body + " " + paidBit(letters[i].Paid) + "\n"
		}
	}
	return out
}

func findMember(symbol string) *Member {
	for i := 0; i < len(members); i++ {
		if members[i].Symbol == symbol {
			return &members[i]
		}
	}
	return nil
}

func renderWallet(symbol string) string {
	sp := find(symbol)
	if sp == nil {
		return "wallet:\n"
	}
	out := "wallet:\n"
	shown := false
	for i := 0; i < len(balances); i++ {
		if balances[i].Owner == sp.Creator && balances[i].Amount > 0 {
			out += strconv.FormatInt(balances[i].Amount, 10) + " " + balances[i].Symbol + "\n"
			shown = true
		}
	}
	if !shown {
		m := findMember(symbol)
		if m != nil {
			for i := 0; i < len(m.Held); i++ {
				if m.Amount[i] > 0 {
					out += strconv.FormatInt(m.Amount[i], 10) + " " + m.Held[i] + "\n"
				}
			}
		}
	}
	out += "pool_coins: " + strconv.Itoa(len(poolSymbol)) + "\n"
	out += "pool_gnot: " + strconv.Itoa(len(members)) + "\n"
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

func cleanHandle(handle string) string {
	handle = strings.TrimSpace(handle)
	handle = strings.TrimPrefix(handle, "@")
	out := ""
	for i := 0; i < len(handle); i++ {
		c := handle[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' {
			out += string(c)
		}
	}
	if len(out) > maxName {
		out = out[:maxName]
	}
	return out
}

