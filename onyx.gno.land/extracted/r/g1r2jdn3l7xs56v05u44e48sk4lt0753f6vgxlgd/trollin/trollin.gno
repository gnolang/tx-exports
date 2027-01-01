package trollin

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	templateID = "creatorcoin/v1"
	realmPath  = "gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/trollin"
	supply     = int64(21000)
	decimals   = 0
	minSymbol  = 2
	maxSymbol  = 6
	maxArt     = 4000
	maxArtLine = 80
	mintFee    = int64(11000000)
	mintFlat   = int64(1000000)
	pageBurn    = int64(10)
	maxChapters = 2100
	basket     = int64(200)
	otherGrant = int64(100)
	maxPicks   = 10
	cohort     = 9
	// Chain blocks are about 3 seconds. 28800 blocks is one day.
	// Epochs: 3 days, then 3 weeks, then one year forever.
	stepDay   = int64(28800)
	stepWeek  = int64(201600)
	stepYear  = int64(10368000)
)

type Space struct {
	Creator address
	Symbol  string
	Art    string
	Height int64
}

type Chapter struct {
	Symbol string
	Body   string
	Kind   int
	Lock   string
	Word   string
	Opener string
	ID     int64
	Author string
	Pin    bool
	Saver  string
	Gone   string
}

var spaces []Space
var chapters []Chapter
var nextChapterID int64 = 1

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
var basePot int64
var savings int64
var growthLine int64
var epochAt int64
var epochIndex int64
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

func Setup(cur realm, symbol, art string) {
	openSpace(cur, symbol, art, false)
}

func Join(cur realm, symbol, art string) {
	openSpace(cur, symbol, art, true)
}

func openSpace(cur realm, symbol, art string, poor bool) {
	mustDirect()
	caller := unsafe.OriginCaller()
	if mintedBy(caller) {
		panic("address already minted")
	}
	catchEpoch()
	sent := ugnotSent()
	symbol = normalizeSymbol(symbol)
	art = chapterText(art)

	if !validSymbol(symbol) {
		panic("bad symbol")
	}
	if taken(symbol) {
		panic("symbol taken")
	}
	spaces = append(spaces, Space{
		Creator: caller,
		Symbol:  symbol,
		Art:     art,
		Height:  runtime.ChainHeight(),
	})

	price := joinPool(cur, symbol, caller, poor)
	if sent < price {
		panic("send " + strconv.FormatInt(price, 10) + "ugnot")
	}
	if sent > price {
		pay(cur, caller, sent-price)
	}
	mustSolvent(cur)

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
	if strings.HasPrefix(path, "slow:") {
		return renderSlow(path[len("slow:"):])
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
		out += spaces[i].Symbol + " " + spaces[i].Symbol + "\n"
	}
	return out
}

func renderOne(sp *Space) string {
	out := sp.Symbol + " (" + sp.Symbol + ")\n"
	out += "name: " + sp.Symbol + "\n"
	out += "supply: " + strconv.Itoa(int(supply)) + "\n"
	out += "decimals: " + strconv.Itoa(decimals) + "\n"
	out += "template: " + templateID + "\n"
	out += "creator: " + sp.Creator.String() + "\n"
	out += "grc20: " + tokenID(sp.Symbol) + "\n"
	out += "height: " + strconv.FormatInt(sp.Height, 10) + "\n"
	out += renderPoolQuote(sp.Symbol)
	out += renderWallet(sp.Symbol)
	if sp.Art != "" {
		out += "\n" + sp.Art + "\n"
	}
	out += renderChapters(sp.Symbol)
	return out
}

func renderPoolQuote(symbol string) string {
	have := poolBalance(symbol)
	buy := int64(0)
	if have > 1 {
		buy = fillCost(symbol, 1)
		if buy < 0 {
			buy = 0
		}
	}
	sell := quoteSellQuoted(symbol, 1)
	base := basePerCoin()
	outN := int64(0)
	i := poolIndex(symbol)
	if i >= 0 && i < len(coinOut) {
		outN = coinOut[i]
	}
	return "POOL " + strconv.FormatInt(have, 10) + " " + strconv.FormatInt(buy, 10) + " " + strconv.FormatInt(sell, 10) + " " + strconv.FormatInt(base, 10) + " " + strconv.FormatInt(outN, 10) + "\n"
}

func overPct(raw int64) (int64, bool) {
	if raw < 0 || raw > 200 {
		return 0, false
	}
	return raw, true
}

func redeemOne(symbol string) int64 {
	v := quoteSellQuoted(symbol, 1)
	if v <= 0 {
		v = unitRedeem()
	}
	return v
}

func overOf(price, redeem int64) int64 {
	if price <= redeem || redeem <= 0 || price <= 0 {
		return 0
	}
	gap := price - redeem
	if gap > (1<<62)/100 {
		return 1 << 62
	}
	return gap * 100 / redeem
}

func quoteBuyBudget(symbol string, budget int64) string {
	have := poolBalance(symbol)
	max := int64(0)
	if have > 1 {
		max = have - 1
	}
	redeem := redeemOne(symbol)
	coins := poolCoinsUnder(symbol, 1<<62, max, budget)
	cost := int64(0)
	if coins > 0 {
		cost = fillCost(symbol, coins)
		if cost <= 0 || cost > budget {
			coins = 0
			cost = 0
		}
	}
	each := int64(0)
	if coins > 0 && cost > 0 {
		each = cost / coins
	}
	one := int64(0)
	if have > 1 {
		got := fillCost(symbol, 1)
		if got > 0 {
			one = got
		}
	}
	back := budget - cost
	return "buy: " + strconv.FormatInt(coins, 10) +
		"\ncost: " + strconv.FormatInt(cost, 10) +
		"\nback: " + strconv.FormatInt(back, 10) +
		"\nredeem: " + strconv.FormatInt(redeem, 10) +
		"\ncap: 0" +
		"\neach: " + strconv.FormatInt(each, 10) +
		"\nover: " + strconv.FormatInt(overOf(each, redeem), 10) +
		"\none: " + strconv.FormatInt(one, 10) +
		"\noneover: " + strconv.FormatInt(overOf(one, redeem), 10) +
		"\nopen: " + strconv.FormatInt(coins, 10) + "\n"
}

func renderQuote(raw string) string {
	parts := strings.Split(raw, ":")
	if len(parts) < 2 {
		return "bad quote"
	}
	symbol := normalizeSymbol(parts[0])
	if find(symbol) == nil {
		return "bad quote"
	}
	if parts[1] == "sell" {
		if len(parts) < 3 || len(parts) > 4 {
			return "bad quote"
		}
		n, err := strconv.Atoi(parts[2])
		if err != nil || n <= 0 {
			return "bad quote"
		}
		coins := int64(n)
		who := ""
		if len(parts) == 4 {
			who = parts[3]
		}
		return quoteSellCoins(symbol, coins, who)
	}
	if parts[1] == "buy" {
		if len(parts) < 4 || len(parts) > 5 {
			return "bad quote"
		}
		n, err := strconv.Atoi(parts[2])
		pct, err2 := strconv.Atoi(parts[3])
		if err != nil || err2 != nil || n <= 0 {
			return "bad quote"
		}
		if _, ok := overPct(int64(pct)); !ok {
			return "bad spread"
		}
		return quoteBuyBudget(symbol, int64(n))
	}
	if len(parts) > 4 {
		return "bad quote"
	}
	n, err := strconv.Atoi(parts[1])
	if err != nil || n <= 0 {
		return "bad quote"
	}
	if len(parts) >= 3 {
		flag, err2 := strconv.Atoi(parts[2])
		if err2 != nil {
			return "bad quote"
		}
		if flag == 1000001 {
			who := ""
			if len(parts) == 4 {
				who = parts[3]
			}
			return quoteSellCoins(symbol, int64(n), who)
		}
		if _, ok := overPct(int64(flag)); !ok {
			return "bad spread"
		}
	}
	return quoteBuyBudget(symbol, int64(n))
}

func quoteSellCoins(symbol string, coins int64, who string) string {
	if coins <= 0 {
		return "bad quote"
	}
	held := circulating()
	if who != "" {
		addr, ok := parseAddr(who)
		if !ok {
			return "bad quote"
		}
		held = balanceOf(addr, symbol)
	}
	sold := int64(0)
	paid := int64(0)
	if coins <= held {
		got := quoteSellQuoted(symbol, coins)
		if got > 0 {
			sold = coins
			paid = got
		}
	}
	return "sell: " + strconv.FormatInt(sold, 10) + "\npaid: " + strconv.FormatInt(paid, 10) + "\nheld: " + strconv.FormatInt(held, 10) + "\n"
}

func mustDirect() {
	if unsafe.PreviousRealm().PkgPath() != "" {
		panic("direct call only")
	}
}

func realmGnot(cur realm) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return coinAmount(b.GetCoins(unsafe.CurrentRealm().Address()), "ugnot")
}

func mustPoolPay(cur realm, amount int64) {
	if amount <= 0 || escrowGnot > (1<<62)-amount || realmGnot(cur) < amount+escrowGnot {
		panic("pool cannot pay")
	}
}

func mustSolvent(cur realm) {
	if basePot < 0 || savings < 0 || bonusTotal < 0 || poolGnot < 0 {
		panic("pool cannot pay")
	}
	need := basePot + savings
	if need < basePot {
		panic("pool cannot pay")
	}
	withBonus := need + bonusTotal
	if withBonus < need || poolGnot < withBonus {
		panic("pool cannot pay")
	}
	have := realmGnot(cur)
	if have < poolGnot+escrowGnot || poolGnot+escrowGnot < poolGnot {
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

func joinPool(cur realm, symbol string, caller address, poor bool) int64 {
	poolSymbol = append(poolSymbol, symbol)
	poolAmount = append(poolAmount, supply)
	coinBonus = append(coinBonus, 0)
	coinOut = append(coinOut, 0)
	burnedAmt = append(burnedAmt, 0)
	mintGRC(cur, symbol)
	if !poor && circulating() == 0 {
		if poolBalance(symbol) < basket {
			panic("pool short")
		}
		withdraw(symbol, basket)
		credit(caller, symbol, basket)
		basePot += mintFee
		poolGnot += mintFee
		openEpoch()
		return mintFee
	}
	if poor {
		door := saveDoor()
		if door {
			savings += mintFlat
		} else {
			basePot += mintFlat
		}
		poolGnot += mintFlat
		return mintFlat
	}
	b := basePerCoin()
	if b <= 0 {
		panic("mint too dear")
	}
	held, amts := planBasket(symbol)
	door := saveDoor()
	price := int64(0)
	coins := int64(0)
	extras := make([]int64, len(held))
	for i := 0; i < len(held); i++ {
		extra := coinExtra(held[i])
		part := mul(amts[i], b+extra)
		if price > (1<<62)-part {
			panic("mint underfunded")
		}
		price += part
		coins += amts[i]
		extras[i] = mul(amts[i], extra)
	}
	if price > (1<<62)-mintFlat {
		panic("mint underfunded")
	}
	price += mintFlat
	for i := 0; i < len(held); i++ {
		if extras[i] > 0 {
			addBonus(held[i], extras[i])
		}
	}
	for i := 0; i < len(held); i++ {
		withdraw(held[i], amts[i])
		credit(caller, held[i], amts[i])
	}
	basePot += mul(coins, b)
	if door {
		savings += mintFlat
	} else {
		basePot += mintFlat
	}
	poolGnot += price
	return price
}

func Buy(cur realm, symbol string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	sent := ugnotSent()
	if sent <= 0 {
		panic("not enough gnot")
	}
	catchEpoch()
	n, paid := peekFill(symbol, sent)
	if n > 0 {
		got := takePool(caller, symbol, n)
		if got != paid || got > sent {
			panic("spent more than sent")
		}
		paid = got
	}
	if sent > paid {
		pay(cur, caller, sent-paid)
	}
	mustSolvent(cur)
	chain.Emit(
		"Buy",
		"symbol", symbol,
		"coins", strconv.FormatInt(n, 10),
		"paid", strconv.FormatInt(paid, 10),
		"buyer", caller.String(),
	)
}

type slowOrder struct {
	Buyer  address
	Hash   string
	Gnot   int64
	Ceil   int64
	Coins  int64
	Height int64
}

var slowOrders []slowOrder
var escrowGnot int64

func CommitBuy(cur realm, hash string, ceil int64, coins int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	if slowAt(caller) >= 0 {
		panic("slow buy open")
	}
	sent := ugnotSent()
	if sent <= 0 {
		panic("not enough gnot")
	}
	hash = strings.ToLower(strings.TrimSpace(hash))
	if !hexHash(hash) || ceil <= 0 || coins <= 0 || coins >= supply {
		panic("bad amount")
	}
	if escrowGnot > (1<<62)-sent {
		panic("pool cannot pay")
	}
	catchEpoch()
	slowOrders = append(slowOrders, slowOrder{
		Buyer:  caller,
		Hash:   hash,
		Gnot:   sent,
		Ceil:   ceil,
		Coins:  coins,
		Height: runtime.ChainHeight(),
	})
	escrowGnot += sent
	mustSolvent(cur)
	chain.Emit(
		"CommitBuy",
		"buyer", caller.String(),
		"gnot", strconv.FormatInt(sent, 10),
		"coins", strconv.FormatInt(coins, 10),
	)
}

func RevealBuy(cur realm, symbol, salt string) {
	mustDirect()
	if ugnotSent() != 0 {
		panic("no gnot")
	}
	caller := unsafe.OriginCaller()
	i := slowAt(caller)
	if i < 0 {
		panic("no slow buy")
	}
	order := slowOrders[i]
	if runtime.ChainHeight() <= order.Height {
		panic("wait one block")
	}
	symbol = normalizeSymbol(symbol)
	if !cleanSalt(salt) || slowHash(symbol, salt) != order.Hash {
		panic("bad reveal")
	}
	if find(symbol) == nil {
		panic("unknown coin")
	}
	catchEpoch()
	n, paid := peekFill(symbol, order.Gnot)
	if slowTooDear(paid, n, order.Ceil) {
		refundSlow(cur, i)
		mustSolvent(cur)
		chain.Emit("SlowRefund", "buyer", caller.String(), "gnot", strconv.FormatInt(order.Gnot, 10))
		return
	}
	dropSlow(i)
	got := takePool(caller, symbol, n)
	if got != paid || got > order.Gnot {
		panic("quote moved")
	}
	if order.Gnot > got {
		pay(cur, caller, order.Gnot-got)
	}
	mustSolvent(cur)
	chain.Emit(
		"RevealBuy",
		"symbol", symbol,
		"coins", strconv.FormatInt(n, 10),
		"paid", strconv.FormatInt(got, 10),
		"buyer", caller.String(),
	)
}

func CancelBuy(cur realm) {
	mustDirect()
	if ugnotSent() != 0 {
		panic("no gnot")
	}
	caller := unsafe.OriginCaller()
	i := slowAt(caller)
	if i < 0 {
		panic("no slow buy")
	}
	gnot := slowOrders[i].Gnot
	refundSlow(cur, i)
	mustSolvent(cur)
	chain.Emit("CancelBuy", "buyer", caller.String(), "gnot", strconv.FormatInt(gnot, 10))
}

func slowTooDear(paid, n, ceil int64) bool {
	if n <= 0 || paid <= 0 || ceil <= 0 {
		return true
	}
	if ceil > (1<<62)/105 {
		return paid/n > ceil
	}
	return paid/n > ceil*105/100
}

func slowAt(who address) int {
	want := strings.ToLower(who.String())
	for i := 0; i < len(slowOrders); i++ {
		if strings.ToLower(slowOrders[i].Buyer.String()) == want {
			return i
		}
	}
	return -1
}

func dropSlow(i int) {
	gnot := slowOrders[i].Gnot
	slowOrders = append(slowOrders[:i], slowOrders[i+1:]...)
	escrowGnot -= gnot
	if escrowGnot < 0 {
		panic("pool cannot pay")
	}
}

func refundSlow(cur realm, i int) {
	who := slowOrders[i].Buyer
	gnot := slowOrders[i].Gnot
	dropSlow(i)
	pay(cur, who, gnot)
}

func peekFill(symbol string, budget int64) (int64, int64) {
	have := poolBalance(symbol)
	max := int64(0)
	if have > 1 {
		max = have - 1
	}
	n := poolCoinsUnder(symbol, 1<<62, max, budget)
	if n <= 0 {
		return 0, 0
	}
	paid := fillCost(symbol, n)
	if paid <= 0 || paid > budget {
		return 0, 0
	}
	return n, paid
}

func hexHash(hash string) bool {
	if len(hash) != 64 {
		return false
	}
	for i := 0; i < len(hash); i++ {
		c := hash[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func cleanSalt(salt string) bool {
	if len(salt) < 16 || len(salt) > 64 {
		return false
	}
	for i := 0; i < len(salt); i++ {
		c := salt[i]
		if c <= 32 || c > 126 {
			return false
		}
	}
	return true
}

func slowHash(symbol, salt string) string {
	sum := sha256.Sum256([]byte(symbol + "\n" + salt))
	return hex.EncodeToString(sum[:])
}

func renderSlow(raw string) string {
	addr, ok := parseAddr(strings.TrimSpace(raw))
	if !ok {
		return "bad address"
	}
	i := slowAt(addr)
	if i < 0 {
		return "none\n"
	}
	order := slowOrders[i]
	return "hash: " + order.Hash +
		"\ngnot: " + strconv.FormatInt(order.Gnot, 10) +
		"\nceil: " + strconv.FormatInt(order.Ceil, 10) +
		"\ncoins: " + strconv.FormatInt(order.Coins, 10) +
		"\nheight: " + strconv.FormatInt(order.Height, 10) + "\n"
}

func Sell(cur realm, symbol string, amount int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	if amount <= 0 || balanceOf(caller, symbol) < amount {
		panic("not enough coins")
	}
	catchEpoch()
	paid := givePool(cur, caller, symbol, amount)
	if paid <= 0 {
		panic("pool cannot pay")
	}
	mustSolvent(cur)
	chain.Emit(
		"Sell",
		"symbol", symbol,
		"coins", strconv.FormatInt(amount, 10),
		"paid", strconv.FormatInt(paid, 10),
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

func freshChapter(symbol, body string) Chapter {
	id := nextChapterID
	nextChapterID++
	return Chapter{Symbol: symbol, Body: body, ID: id}
}

func EditArt(cur realm, symbol string, changeID int64, body string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	symbol = normalizeSymbol(symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	if changeID < 0 {
		panic("nothing to edit")
	}
	text := chapterText(body)
	if changeID == 0 {
		if caller != sp.Creator {
			panic("not your chapter")
		}
		sp.Art = text
		return
	}
	ch := takeChapter(symbol, changeID)
	if ch.Gone != "" {
		panic("chapter is gone")
	}
	if ch.Pin {
		panic("chapter is saved")
	}
	if ch.Kind == 1 {
		panic("not your chapter")
	}
	if ch.Author != "" {
		if ch.Author != tickerOf(caller) {
			panic("not your chapter")
		}
	} else if caller != sp.Creator {
		panic("not your chapter")
	}
	ch.Body = text
}

func burnPage(caller address, symbol string) {
	burnCoin(caller, symbol, pageBurn)
}

func WriteChapter(cur realm, symbol, body string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	author := mustMinter(caller)
	symbol = normalizeSymbol(symbol)
	sp := find(symbol)
	if sp == nil {
		panic("unknown coin")
	}
	text := chapterText(body)
	if countChapters(symbol) >= maxChapters {
		panic("too many chapters")
	}
	burnPage(caller, symbol)
	ch := freshChapter(symbol, text)
	ch.Author = author
	chapters = append(chapters, ch)
	chain.Emit("WriteChapter", "symbol", symbol, "by", ch.Author)
}

func PinChapter(cur realm, symbol string, id int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	name := mustMinter(caller)
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	if id <= 0 {
		panic("first page stays")
	}
	ch := takeChapter(symbol, id)
	if ch.Gone != "" {
		panic("chapter is gone")
	}
	if ch.Pin {
		panic("already saved")
	}
	burnPage(caller, symbol)
	ch.Pin = true
	ch.Saver = name
	chain.Emit("PinChapter", "symbol", symbol, "chapter", strconv.FormatInt(id, 10), "by", name)
}

func DropChapter(cur realm, symbol string, id int64) {
	mustDirect()
	caller := unsafe.OriginCaller()
	name := mustMinter(caller)
	symbol = normalizeSymbol(symbol)
	if find(symbol) == nil {
		panic("unknown coin")
	}
	if id <= 0 {
		panic("first page stays")
	}
	ch := takeChapter(symbol, id)
	if ch.Gone != "" {
		panic("chapter is gone")
	}
	if ch.Pin {
		panic("chapter is saved")
	}
	burnPage(caller, symbol)
	ch.Gone = name
	ch.Body = ""
	chain.Emit("DropChapter", "symbol", symbol, "chapter", strconv.FormatInt(id, 10), "by", name)
}

func screenText(art string) string {
	art = expandBreaks(art)
	for i := 0; i < len(art); i++ {
		c := art[i]
		if c != '\n' && (c < 32 || c > 126) {
			panic("bad chapter")
		}
	}
	return art
}

func chapterText(art string) string {
	art = screenText(art)
	if strings.TrimSpace(art) == "" {
		panic("nothing to add")
	}
	return art
}

func tickerOf(caller address) string {
	for i := 0; i < len(spaces); i++ {
		if spaces[i].Creator == caller {
			return spaces[i].Symbol
		}
	}
	return ""
}

func mustMinter(caller address) string {
	name := tickerOf(caller)
	if name == "" {
		panic("mint a coin first")
	}
	return name
}

func countChapters(symbol string) int {
	n := 0
	for i := 0; i < len(chapters); i++ {
		if chapters[i].Symbol == symbol {
			n++
		}
	}
	return n
}

func takeChapter(symbol string, id int64) *Chapter {
	symbol = normalizeSymbol(symbol)
	if id <= 0 {
		panic("no chapter")
	}
	for i := 0; i < len(chapters); i++ {
		if chapters[i].Symbol == symbol && chapters[i].ID == id {
			return &chapters[i]
		}
	}
	panic("no chapter")
}

func renderChapters(symbol string) string {
	out := "@@CHAPTERS\n"
	for i := 0; i < len(chapters); i++ {
		if chapters[i].Symbol != symbol {
			continue
		}
		ch := chapters[i]
		id := strconv.FormatInt(ch.ID, 10)
		if ch.Gone != "" {
			out += "CHAPTER " + id + " gone\n"
			if ch.Author != "" {
				out += "BY " + ch.Author + "\n"
			}
			out += "DROPPED " + ch.Gone + "\n"
			continue
		}
		if ch.Kind == 0 || ch.Kind == 3 {
			label := "public"
			if ch.Kind == 3 {
				label = "ascii"
			}
			out += "CHAPTER " + id + " " + label + "\n"
			if ch.Author != "" {
				out += "BY " + ch.Author + "\n"
			}
			if ch.Pin {
				if ch.Saver != "" {
					out += "PIN " + ch.Saver + "\n"
				} else {
					out += "PIN\n"
				}
			}
			out += bodyBlock(ch.Body)
		} else if ch.Kind == 1 {
			if ch.Opener == "" {
				out += "CHAPTER " + id + " word shut\n"
			} else {
				out += "CHAPTER " + id + " word open\n"
				out += "BY " + ch.Opener + "\n"
				out += "KEY " + strconv.Itoa(len(ch.Word)) + "\n"
				out += ch.Word + "\n"
			}
			if ch.Pin {
				if ch.Saver != "" {
					out += "PIN " + ch.Saver + "\n"
				} else {
					out += "PIN\n"
				}
			}
			out += bodyBlock(ch.Body)
		} else {
			out += "CHAPTER " + id + " public\n"
			if ch.Author != "" {
				out += "BY " + ch.Author + "\n"
			} else if ch.Opener != "" {
				out += "BY " + ch.Opener + "\n"
			}
			if ch.Pin {
				if ch.Saver != "" {
					out += "PIN " + ch.Saver + "\n"
				} else {
					out += "PIN\n"
				}
			}
			out += bodyBlock(ch.Body)
		}
	}
	return out
}

func bodyBlock(body string) string {
	return "BODY " + strconv.Itoa(len(body)) + "\n" + body + "\n"
}

func expandBreaks(s string) string {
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

func wrapSay(text string) string {
	text = expandBreaks(text)
	parts := strings.Split(text, "\n")
	out := ""
	for i := 0; i < len(parts); i++ {
		if i > 0 {
			out += "\n"
		}
		out += wrapLine(parts[i])
	}
	return out
}

func wrapLine(line string) string {
	if len(line) <= maxArtLine {
		return line
	}
	out := ""
	rest := line
	for len(rest) > maxArtLine {
		cut := maxArtLine
		space := -1
		for j := 0; j < maxArtLine && j < len(rest); j++ {
			if rest[j] == ' ' {
				space = j
			}
		}
		if space > 8 {
			cut = space
		}
		piece := strings.TrimSpace(rest[:cut])
		rest = strings.TrimSpace(rest[cut:])
		if piece == "" {
			break
		}
		if out != "" {
			out += "\n"
		}
		out += piece
	}
	rest = strings.TrimSpace(rest)
	if rest != "" {
		if out != "" {
			out += "\n"
		}
		out += rest
	}
	return out
}

func Say(cur realm, text string) {
	mustDirect()
	caller := unsafe.OriginCaller()
	from := ownSymbol(caller)
	about, body := splitAbout(text)
	body = cleanArt(wrapSay(body))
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

func basePerCoin() int64 {
	c := circulating()
	if c <= 0 || basePot <= 0 {
		return 0
	}
	return basePot / c
}

func epochLen(i int64) int64 {
	if i < 3 {
		return stepDay
	}
	if i < 6 {
		return stepWeek
	}
	return stepYear
}

func openEpoch() {
	if epochAt != 0 {
		return
	}
	h := runtime.ChainHeight()
	if h == 0 {
		h = 1
	}
	epochAt = h
	epochIndex = 0
	growthLine = basePerCoin() * 120 / 100
}

func catchEpoch() {
	if epochAt == 0 {
		return
	}
	now := runtime.ChainHeight()
	passed := false
	guard := 0
	for guard < 400 && now >= epochAt+epochLen(epochIndex) {
		epochAt += epochLen(epochIndex)
		epochIndex++
		passed = true
		guard++
	}
	if !passed {
		return
	}
	growthLine = basePerCoin() * 120 / 100
	if savings > 0 {
		if basePot > (1<<62)-savings {
			panic("pool cannot pay")
		}
		basePot += savings
		savings = 0
	}
}

func saveDoor() bool {
	b := basePerCoin()
	if growthLine <= 0 || b <= 0 {
		return false
	}
	return b*100 > growthLine*120
}

func buyTake() int64 {
	b := basePerCoin()
	if growthLine > 0 && b >= growthLine {
		return 1
	}
	return 5
}

func coinExtra(symbol string) int64 {
	i := poolIndex(symbol)
	if i < 0 || i >= len(coinOut) || i >= len(coinBonus) {
		return 0
	}
	if coinOut[i] <= 0 || coinBonus[i] <= 0 {
		return 0
	}
	return coinBonus[i] / coinOut[i]
}

func sellPayout(symbol string, amount int64) int64 {
	if amount <= 0 || amount > circulating() {
		return -1
	}
	b := basePerCoin()
	base := mul(amount, b)
	bonus := bonusShare(symbol, amount)
	if bonus < 0 || bonus > bonusTotal {
		return -1
	}
	payout := base + bonus
	if payout < base || basePot < base || poolGnot < payout {
		return -1
	}
	return payout
}

func circulating() int64 {
	total := int64(0)
	for i := 0; i < len(books); i++ {
		have := books[i].Token.TotalSupply()
		inPool := poolBalance(books[i].Symbol)
		if have > inPool {
			total += have - inPool
		}
	}
	return total
}

func quoteSellQuoted(symbol string, amount int64) int64 {
	payout := sellPayout(symbol, amount)
	if payout < 0 {
		return 0
	}
	return payout
}

func fullMintCost() int64 {
	b := basePerCoin()
	if b <= 0 {
		return mintFee
	}
	return mul(basket, b) + mintFlat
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
	out += "poor: " + strconv.FormatInt(mintFlat, 10) + "\n"
	out += "poorcoins: 0\n"
	out += "guide: " + strconv.FormatInt(basePerCoin(), 10) + "\n"
	out += "target: " + strconv.FormatInt(growthLine, 10) + "\n"
	out += "vault: " + strconv.FormatInt(savings, 10) + "\n"
	return out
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

func settleBuy(symbol string, have, amount int64) int64 {
	paid := fillCost(symbol, amount)
	if paid <= 0 {
		panic("bad amount")
	}
	b := basePerCoin()
	cover := mul(amount, b)
	if paid < cover {
		panic("under redeem")
	}
	premium := paid - cover
	take := buyTake()
	poolPart := premium * take / 100
	coinPart := premium - poolPart
	door := saveDoor()
	if basePot > (1<<62)-cover {
		panic("pool cannot pay")
	}
	basePot += cover
	if door {
		if savings > (1<<62)-poolPart {
			panic("pool cannot pay")
		}
		savings += poolPart
	} else if poolPart > 0 {
		if basePot > (1<<62)-poolPart {
			panic("pool cannot pay")
		}
		basePot += poolPart
	}
	addBonus(symbol, coinPart)
	if poolGnot > (1<<62)-paid {
		panic("pool cannot pay")
	}
	poolGnot += paid
	return paid
}

func settleSell(symbol string, amount int64) int64 {
	payout := sellPayout(symbol, amount)
	if payout <= 0 {
		panic("pool cannot pay")
	}
	bonus := takeBonus(symbol, amount)
	base := mul(amount, basePerCoin())
	if base+bonus != payout {
		panic("quote moved")
	}
	basePot -= base
	poolGnot -= payout
	if basePot < 0 || poolGnot < basePot+savings+bonusTotal || poolGnot < 0 {
		panic("pool cannot pay")
	}
	return payout
}

func poolCoinsUnder(symbol string, top, max, budget int64) int64 {
	if top <= 0 || max <= 0 || budget <= 0 {
		return 0
	}
	have := poolBalance(symbol)
	if have <= 1 {
		return 0
	}
	if max > have-1 {
		max = have - 1
	}
	lo := int64(1)
	hi := max
	best := int64(0)
	for lo <= hi {
		mid := (lo + hi) / 2
		cost := fillCost(symbol, mid)
		if cost > 0 && cost <= budget && cost/mid <= top {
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
	b := basePerCoin()
	if b > 0 {
		return b
	}
	return 50000
}

func fillCost(symbol string, n int64) int64 {
	have := poolBalance(symbol)
	if n <= 0 || have <= 1 || n >= have {
		return -1
	}
	last := scarcityAt(have - n + 1)
	if last <= 0 || n > (1<<62)/last {
		return -1
	}
	paid := n * last
	floor := mul(n, basePerCoin())
	one := quoteSellQuoted(symbol, 1)
	if one > 0 {
		redeem := mul(n, one)
		if redeem > paid {
			paid = redeem
		}
	}
	if paid < floor || paid <= 0 {
		return -1
	}
	return paid
}

func takePool(caller address, symbol string, n int64) int64 {
	catchEpoch()
	cost := fillCost(symbol, n)
	if cost <= 0 {
		panic("bad amount")
	}
	paid := settleBuy(symbol, poolBalance(symbol), n)
	if paid != cost {
		panic("quote moved")
	}
	withdraw(symbol, n)
	credit(caller, symbol, n)
	return paid
}

func givePool(cur realm, caller address, symbol string, n int64) int64 {
	catchEpoch()
	if n <= 0 || balanceOf(caller, symbol) < n {
		panic("not enough coins")
	}
	payout := settleSell(symbol, n)
	mustPoolPay(cur, payout)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := unsafe.CurrentRealm().Address()
	debit(caller, symbol, n)
	deposit(symbol, n)
	b.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", payout)})
	return payout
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
	i := poolIndex(symbol)
	if i < 0 || i >= len(coinOut) || amount >= coinOut[i] {
		panic("last coin stays")
	}
	if amount >= circulating() {
		panic("last coin stays")
	}
	if balanceOf(owner, symbol) < amount {
		panic("not enough coins")
	}
	noteOut(symbol, -amount)
	b := mustBook(symbol)
	checkErr(b.Ledger.Burn(owner, amount))
	burnedAmt[i] += amount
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
	return symbol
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
	guide := basePerCoin()
	if guide <= 0 {
		guide = 50000
	}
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
	return symbol
}

func parseAddr(raw string) (address, bool) {
	raw = strings.ToLower(strings.TrimSpace(raw))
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
		out += "name: " + sp.Symbol + "\n"
		out += "coin: " + sp.Symbol + "\n"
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
			one := quoteSellQuoted(lines[i].Symbol, 1)
			out += strconv.FormatInt(lines[i].Amount, 10) + " " + lines[i].Symbol + " " + strconv.FormatInt(one, 10) + "\n"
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
	out += "accrued: " + strconv.FormatInt(basePot, 10) + "\n"
	val := basePerCoin()
	out += "value: " + strconv.FormatInt(val, 10) + "\n"
	out += "guide: " + strconv.FormatInt(growthLine, 10) + "\n"
	out += "vault: " + strconv.FormatInt(savings, 10) + "\n"
	out += "full: " + strconv.FormatInt(fullMintCost(), 10) + "\n"
	out += "path: " + strconv.FormatInt(growthLine, 10) + "\n"
	out += "band: " + strconv.FormatInt(growthLine*120/100, 10) + "\n"
	out += "cushion: " + strconv.FormatInt(savings, 10) + "\n"
	out += "fee: " + strconv.FormatInt(buyTake()*100, 10) + "\n"
	out += "keep: " + strconv.FormatInt(buyTake(), 10) + "\n"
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

