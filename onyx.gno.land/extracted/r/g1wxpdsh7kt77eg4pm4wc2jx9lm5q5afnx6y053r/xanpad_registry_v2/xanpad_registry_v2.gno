// Package xanpad_registry_v2 is the Xanpad launch registry (v2: 15 GNOT launch fee) (Gnome Tavern
// Hackathon, Onyx testnet only — play money, no value).
//
// Xanpad launches REAL GRC20 tokens: every launched token is its own
// deployed token realm plus its own bonding-curve pool realm. A Gno
// realm cannot deploy another realm, so a launch is a two-step flow:
//
//  1. The creator calls RequestLaunch (15 GNOT fee) — an on-chain
//     launch request. The request is public and refundable
//     (CancelRequest) until it is fulfilled.
//  2. The deployer (keeper) deploys the token realm + pool realm
//     off-chain (deploy/deploy-xanpad.py), then calls RegisterToken.
//     The pool self-registers as the trade pusher for its symbol at
//     its own init (RegisterPool); the keeper can override a squatted
//     pool registration with SetPool.
//
// The registry is the single read-model for the frontend: token
// metadata + live curve stats (pushed by the pools on every trade)
// + the global trade feed (last 100 trades, newest first). Pools
// push trades cross-realm (RecordTrade); only the registered pool
// for a symbol may push for it.
//
// Trading math lives in the pool realms (xanpad_pool): constant
// product with virtual reserves 30 GNOT + 1,000,000,000 whole tokens,
// 1% trade fee split 50/50 creator/platform. The pool forwards the
// platform half to this registry on every trade; creator fees stay
// in the pool and are claimable there.
//
// Security notes:
//   - Every state-changing entry requires cur.Previous().IsUserCall()
//     (or IsCode for pool-initiated RegisterPool/RecordTrade).
//   - The creation fee is only counted as platform fees once the
//     launch is fulfilled (RegisterToken); a cancelled request is
//     refunded in full, so the keeper can never claim a fee for a
//     launch that did not happen.
//   - Getters return values/copies, never pointers to internal
//     state. Render shows only numbers and symbols — never
//     user-supplied text.
package xanpad_registry_v2

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Registry parameters.
const (
	creationFee    = int64(15000000) // 15 GNOT to request a launch
	feeBps         = int64(100)      // 1% trade fee (100 bps), kept for reference
	maxHistory     = 50              // price points kept per token
	maxTrades      = 100             // trade events kept (ring buffer)
	maxImageURLLen = 500             // max image URL length
	totalSupply    = int64(1000000000)
	initialPrice   = int64(30000) // 0.03 ugnot per whole token at launch
)

// Request is one pending (or fulfilled/cancelled) launch request.
type Request struct {
	Symbol      string
	Name        string
	Description string
	ImageURL    string
	Creator     address
	Height      int64
	Status      string // "pending", "fulfilled", "cancelled"
}

// Token is one registered (launched) token's metadata. Live curve
// stats live in TokenStats and are pushed by the pool.
type Token struct {
	Symbol        string
	Name          string
	Description   string
	ImageURL      string
	Creator       address
	CreatedHeight int64
	TokenPath     string
	PoolPath      string
}

// TokenStats is one token's live trading state, pushed by its pool
// on every trade.
type TokenStats struct {
	Trades       int64
	VolumeGnot   int64
	CreatorFees  int64
	LastPrice    int64
	PoolGnot     int64
	TokenReserve int64
	PriceHistory []int64
	Traders      map[address]bool
}

// Trade is one recorded Buy or Sell, kept in a bounded ring
// buffer (last maxTrades events, oldest first in storage).
type Trade struct {
	Trader      address
	Symbol      string
	Side        string // "buy" or "sell"
	GnotAmount  int64  // ugnot in for buys; gross ugnot out (before fee) for sells
	TokenAmount int64  // whole tokens out for buys; whole tokens in for sells
	PriceMicro  int64  // price (micro-ugnot/token) right after the trade
	Height      int64
}

var (
	keeper       address
	requests     map[string]*Request
	requestOrder []string // symbols in request order
	tokens       map[string]*Token
	tokenOrder   []string // symbols in registration order
	pools        map[string]address
	stats        map[string]*TokenStats
	trades       []Trade
	platformFees int64
	totalTrades  int64
	totalVolume  int64
	totalFees    int64
)

func init(cur realm) {
	keeper = cur.Previous().Address()
	requests = make(map[string]*Request)
	tokens = make(map[string]*Token)
	pools = make(map[string]address)
	stats = make(map[string]*TokenStats)
}

// validImageURL checks an image URL: https only, at most 500
// characters, no whitespace, no "|" (it would break the pipe-delimited
// formats), and either a Vercel Blob host
// (*.blob.vercel-storage.com) or an image extension (.png/.jpg/
// .jpeg/.webp/.gif, case-insensitive, query strings and fragments
// allowed). SVG is deliberately rejected (it can carry scripts).
func validImageURL(u string) bool {
	if len(u) == 0 || len(u) > maxImageURLLen {
		return false
	}
	if strings.ContainsAny(u, " \t\n\r|") {
		return false
	}
	if !strings.HasPrefix(u, "https://") {
		return false
	}
	rest := u[len("https://"):]
	if len(rest) == 0 {
		return false
	}
	host := rest
	if i := strings.Index(rest, "/"); i >= 0 {
		host = rest[:i]
	}
	if strings.HasSuffix(host, ".blob.vercel-storage.com") || host == "blob.vercel-storage.com" {
		return true
	}
	base := strings.ToLower(u)
	if i := strings.Index(base, "?"); i >= 0 {
		base = base[:i]
	}
	if i := strings.Index(base, "#"); i >= 0 {
		base = base[:i]
	}
	for _, ext := range []string{".png", ".jpg", ".jpeg", ".webp", ".gif"} {
		if strings.HasSuffix(base, ext) {
			return true
		}
	}
	return false
}

// validateLaunch checks name/symbol/description/imageURL and returns
// the uppercased symbol. It does not check uniqueness.
func validateLaunch(name, symbol, description, imageURL string) string {
	if len(name) < 1 || len(name) > 32 {
		panic("name must be 1-32 characters")
	}
	if len(symbol) < 1 || len(symbol) > 8 {
		panic("symbol must be 1-8 characters")
	}
	if len(description) > 280 {
		panic("description must be at most 280 characters")
	}
	if imageURL != "" && !validImageURL(imageURL) {
		panic("image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL")
	}
	if strings.Contains(name, "|") || strings.Contains(name, "\n") || strings.Contains(name, "\r") ||
		strings.Contains(symbol, "|") || strings.Contains(symbol, "\n") || strings.Contains(symbol, "\r") ||
		strings.Contains(description, "|") || strings.Contains(description, "\n") || strings.Contains(description, "\r") {
		panic("name, symbol and description must not contain | or newlines")
	}
	symbol = strings.ToUpper(symbol)
	for _, c := range symbol {
		if !(c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			panic("symbol must be letters and digits only")
		}
	}
	return symbol
}

// sendGnot pays ugnot from the realm. Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// mustToken returns the registered token or panics.
func mustToken(symbol string) *Token {
	t := tokens[symbol]
	if t == nil {
		panic("token not registered")
	}
	return t
}

// mustRequest returns the request or panics.
func mustRequest(symbol string) *Request {
	r := requests[symbol]
	if r == nil {
		panic("request not found")
	}
	return r
}

// RequestLaunch files a launch request for exactly the creation fee.
// The symbol is uppercased and must not be taken by a pending request
// or a registered token. Returns the symbol (the launch ID).
// The fee stays in the realm balance until the launch is fulfilled;
// it is only counted as platform fees at RegisterToken, so a
// cancelled request is always refundable in full.
func RequestLaunch(cur realm, name, symbol, description, imageURL string) string {
	if !cur.Previous().IsUserCall() {
		panic("RequestLaunch must be called directly by a user")
	}
	symbol = validateLaunch(name, symbol, description, imageURL)
	if r, ok := requests[symbol]; ok && r.Status == "pending" {
		panic("symbol already has a pending launch request")
	}
	if _, ok := tokens[symbol]; ok {
		panic("symbol is already launched")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != creationFee {
		panic("send exactly 15000000 ugnot (15 GNOT) to request a launch")
	}
	caller := cur.Previous().Address()
	if _, ok := requests[symbol]; !ok {
		requestOrder = append(requestOrder, symbol)
	}
	requests[symbol] = &Request{
		Symbol:      symbol,
		Name:        name,
		Description: description,
		ImageURL:    imageURL,
		Creator:     caller,
		Height:      runtime.ChainHeight(),
		Status:      "pending",
	}
	return symbol
}

// CancelRequest cancels the caller's own pending request and refunds
// the creation fee in full.
func CancelRequest(cur realm, symbol string) {
	if !cur.Previous().IsUserCall() {
		panic("CancelRequest must be called directly by a user")
	}
	r := mustRequest(symbol)
	if r.Status != "pending" {
		panic("only a pending request can be cancelled")
	}
	caller := cur.Previous().Address()
	if caller != r.Creator {
		panic("only the request creator can cancel it")
	}
	r.Status = "cancelled"
	sendGnot(cur, caller, creationFee)
}

// RegisterPool records a pool realm as the authorized trade pusher
// for a symbol. It is called by the pool realm itself at its init
// (cross-realm), so the caller must be code, not a user. First come,
// first served: a symbol's pool can only be registered once this
// way. The keeper can override a squatted registration with SetPool.
func RegisterPool(cur realm, symbol string) {
	if !cur.Previous().IsCode() {
		panic("RegisterPool must be called by a realm (the pool itself)")
	}
	if _, ok := pools[symbol]; ok {
		panic("pool already registered for symbol")
	}
	pools[symbol] = cur.Previous().Address()
}

// SetPool lets the keeper set or override the authorized pool for a
// symbol (remediation if a pool registration was squatted, or if a
// pool realm is ever redeployed).
func SetPool(cur realm, symbol, poolPath string) {
	if !cur.Previous().IsUserCall() {
		panic("SetPool must be called directly by a user")
	}
	if cur.Previous().Address() != keeper {
		panic("only the keeper can set a pool")
	}
	pools[symbol] = chain.PackageAddress(poolPath)
}

// RegisterToken registers a launched token: the keeper records the
// deployed token + pool realm paths for a pending request. The pool
// path must match the pool that self-registered for the symbol, so
// a typo (or a wrong pool) cannot be registered. The creation fee
// becomes platform fees here, and only here.
func RegisterToken(cur realm, symbol, tokenPath, poolPath string) string {
	if !cur.Previous().IsUserCall() {
		panic("RegisterToken must be called directly by a user")
	}
	if cur.Previous().Address() != keeper {
		panic("only the keeper can register a token")
	}
	r := mustRequest(symbol)
	if r.Status != "pending" {
		panic("request is not pending")
	}
	if _, ok := tokens[symbol]; ok {
		panic("symbol is already launched")
	}
	poolAddr, ok := pools[symbol]
	if !ok {
		panic("no pool registered for symbol")
	}
	if poolAddr != chain.PackageAddress(poolPath) {
		panic("pool path does not match the registered pool")
	}
	tokens[symbol] = &Token{
		Symbol:        symbol,
		Name:          r.Name,
		Description:   r.Description,
		ImageURL:      r.ImageURL,
		Creator:       r.Creator,
		CreatedHeight: runtime.ChainHeight(),
		TokenPath:     tokenPath,
		PoolPath:      poolPath,
	}
	tokenOrder = append(tokenOrder, symbol)
	r.Status = "fulfilled"
	platformFees += creationFee
	totalFees += creationFee
	return symbol
}

// RecordTrade records one Buy or Sell pushed by the token's pool.
// Only the registered pool for the symbol may call it. The stats
// entry is created lazily on the first push, so a trade that lands
// before RegisterToken is still recorded (metadata is filled in by
// RegisterToken afterwards).
func RecordTrade(cur realm, symbol, side string, trader address, gnotAmount, tokenAmount, priceMicro, creatorFee, platformFee, poolGnot, tokenReserve int64) {
	if !cur.Previous().IsCode() {
		panic("RecordTrade must be called by a realm (the pool)")
	}
	poolAddr, ok := pools[symbol]
	if !ok || poolAddr != cur.Previous().Address() {
		panic("caller is not the registered pool for symbol")
	}
	if side != "buy" && side != "sell" {
		panic("side must be buy or sell")
	}
	st := stats[symbol]
	if st == nil {
		st = &TokenStats{
			LastPrice:    initialPrice,
			TokenReserve: totalSupply,
			PriceHistory: []int64{initialPrice},
			Traders:      make(map[address]bool),
		}
		stats[symbol] = st
	}
	st.Trades++
	st.VolumeGnot += gnotAmount
	st.CreatorFees += creatorFee
	st.LastPrice = priceMicro
	st.PoolGnot = poolGnot
	st.TokenReserve = tokenReserve
	st.PriceHistory = append(st.PriceHistory, priceMicro)
	if len(st.PriceHistory) > maxHistory {
		st.PriceHistory = st.PriceHistory[len(st.PriceHistory)-maxHistory:]
	}
	st.Traders[trader] = true
	trades = append(trades, Trade{
		Trader:      trader,
		Symbol:      symbol,
		Side:        side,
		GnotAmount:  gnotAmount,
		TokenAmount: tokenAmount,
		PriceMicro:  priceMicro,
		Height:      runtime.ChainHeight(),
	})
	if len(trades) > maxTrades {
		trades = trades[len(trades)-maxTrades:]
	}
	totalTrades++
	totalVolume += gnotAmount
	totalFees += creatorFee + platformFee
	platformFees += platformFee
}

// SetImage sets a token's image URL. Only the token creator can
// call it. The URL must pass validImageURL.
func SetImage(cur realm, symbol, imageURL string) {
	if !cur.Previous().IsUserCall() {
		panic("SetImage must be called directly by a user")
	}
	t := mustToken(symbol)
	caller := cur.Previous().Address()
	if caller != t.Creator {
		panic("only the token creator can set its image")
	}
	if !validImageURL(imageURL) {
		panic("image URL must be an https URL up to 500 characters ending in .png, .jpg, .jpeg, .webp or .gif, or a Vercel Blob URL")
	}
	t.ImageURL = imageURL
}

// ClearImage removes a token's image. Only the token creator can
// call it.
func ClearImage(cur realm, symbol string) {
	if !cur.Previous().IsUserCall() {
		panic("ClearImage must be called directly by a user")
	}
	t := mustToken(symbol)
	caller := cur.Previous().Address()
	if caller != t.Creator {
		panic("only the token creator can clear its image")
	}
	t.ImageURL = ""
}

// ClaimPlatformFees pays all accrued platform fees to the keeper.
// Only the keeper can call it.
func ClaimPlatformFees(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("ClaimPlatformFees must be called directly by a user")
	}
	caller := cur.Previous().Address()
	if caller != keeper {
		panic("only the keeper can claim platform fees")
	}
	amount := platformFees
	if amount <= 0 {
		panic("no platform fees to claim")
	}
	platformFees = 0
	sendGnot(cur, caller, amount)
	return amount
}

// Keeper returns the keeper address (the deployer).
func Keeper() address { return keeper }

// PlatformFees returns the accrued, unclaimed platform fees (ugnot).
func PlatformFees() int64 { return platformFees }

// TokenCount returns the number of registered tokens.
func TokenCount() int64 { return int64(len(tokenOrder)) }

// RequestCount returns the number of pending launch requests.
func RequestCount() int64 {
	var n int64
	for _, s := range requestOrder {
		if requests[s].Status == "pending" {
			n++
		}
	}
	return n
}

// PoolAddress returns the registered pool address for a symbol, or
// the empty address if no pool is registered.
func PoolAddress(symbol string) address { return pools[symbol] }

// CreatorOf returns a registered token's creator address.
func CreatorOf(symbol string) address { return mustToken(symbol).Creator }

// Stats returns cumulative (tokens registered, trades, volume in
// ugnot, fees collected in ugnot).
func Stats() (tokensLaunched, tradesN, volumeGnot, fees int64) {
	return int64(len(tokenOrder)), totalTrades, totalVolume, totalFees
}

// priceMicroOf returns the price of one whole token in ugnot, scaled
// by 1e6, from the pushed stats (or the launch price before any trade).
func priceMicroOf(st *TokenStats) int64 {
	if st == nil {
		return initialPrice
	}
	return st.LastPrice
}

// marketCapOf returns the market cap in ugnot (price per token x
// total supply of 1,000,000,000 whole tokens).
func marketCapOf(priceMicro int64) int64 {
	return priceMicro * 1000
}

// formatRequest renders one request as a pipe-delimited line.
// Fields (7 total): symbol[0]|name[1]|description[2]|creator[3]|
// height[4]|status[5]|imageURL[6].
func formatRequest(r *Request) string {
	return strings.Join([]string{
		r.Symbol,
		r.Name,
		r.Description,
		r.Creator.String(),
		strconv.FormatInt(r.Height, 10),
		r.Status,
		r.ImageURL,
	}, "|")
}

// GetRequest returns one launch request as a pipe-delimited line.
func GetRequest(symbol string) string { return formatRequest(mustRequest(symbol)) }

// ListRequests returns pending launch requests, newest first, one
// pipe-delimited line per request. Returns "" when there are none.
func ListRequests() string {
	lines := make([]string, 0, len(requestOrder))
	for i := len(requestOrder) - 1; i >= 0; i-- {
		r := requests[requestOrder[i]]
		if r.Status == "pending" {
			lines = append(lines, formatRequest(r))
		}
	}
	return strings.Join(lines, "\n")
}

// formatToken renders one token as a pipe-delimited line for the
// frontend. Fields (17 total, index in brackets):
// symbol[0]|name[1]|description[2]|creator[3]|createdHeight[4]|
// poolGnot[5]|tokenReserve[6]|priceMicro[7]|marketCapUgnot[8]|
// trades[9]|volumeGnot[10]|traders[11]|creatorFees[12]|
// priceHistoryCSV[13]|imageURL[14]|tokenPath[15]|poolPath[16]
// poolGnot/tokenReserve are the live curve state in ugnot / whole
// tokens; traders counts unique addresses that traded the token
// (holders need an indexer — the token is a real GRC20, so any
// GRC20 indexer or Adena can show balances).
func formatToken(t *Token) string {
	st := stats[t.Symbol]
	var poolGnot, tokenReserve, priceMicro, tradesN, volumeGnot, creatorFees, tradersN int64
	var hist string
	if st == nil {
		poolGnot = 0
		tokenReserve = totalSupply
		priceMicro = initialPrice
		hist = strconv.FormatInt(initialPrice, 10)
	} else {
		poolGnot = st.PoolGnot
		tokenReserve = st.TokenReserve
		priceMicro = st.LastPrice
		tradesN = st.Trades
		volumeGnot = st.VolumeGnot
		creatorFees = st.CreatorFees
		tradersN = int64(len(st.Traders))
		var hb strings.Builder
		for i, p := range st.PriceHistory {
			if i > 0 {
				hb.WriteString(",")
			}
			hb.WriteString(strconv.FormatInt(p, 10))
		}
		hist = hb.String()
	}
	parts := []string{
		t.Symbol,
		t.Name,
		t.Description,
		t.Creator.String(),
		strconv.FormatInt(t.CreatedHeight, 10),
		strconv.FormatInt(poolGnot, 10),
		strconv.FormatInt(tokenReserve, 10),
		strconv.FormatInt(priceMicro, 10),
		strconv.FormatInt(marketCapOf(priceMicro), 10),
		strconv.FormatInt(tradesN, 10),
		strconv.FormatInt(volumeGnot, 10),
		strconv.FormatInt(tradersN, 10),
		strconv.FormatInt(creatorFees, 10),
		hist,
		t.ImageURL,
		t.TokenPath,
		t.PoolPath,
	}
	return strings.Join(parts, "|")
}

// GetToken returns one token as a pipe-delimited line (see
// formatToken for the field order).
func GetToken(symbol string) string { return formatToken(mustToken(symbol)) }

// ListTokens returns every registered token, newest first, one
// pipe-delimited line per token.
func ListTokens() string {
	lines := make([]string, 0, len(tokenOrder))
	for i := len(tokenOrder) - 1; i >= 0; i-- {
		lines = append(lines, formatToken(tokens[tokenOrder[i]]))
	}
	return strings.Join(lines, "\n")
}

// RecentTrades returns the last trades, newest first, one
// pipe-delimited line per trade. Fields per line (7 total):
// trader[0]|symbol[1]|side[2] ("buy" or "sell")|gnotAmount[3]|
// tokenAmount[4]|priceMicro[5]|height[6]. gnotAmount is the ugnot
// sent for buys and the gross ugnot out (before the 1% fee) for
// sells; tokenAmount is whole tokens out for buys and whole tokens
// in for sells. Returns "" when there are no trades yet.
func RecentTrades() string {
	lines := make([]string, 0, len(trades))
	for i := len(trades) - 1; i >= 0; i-- {
		tr := trades[i]
		lines = append(lines, strings.Join([]string{
			tr.Trader.String(),
			tr.Symbol,
			tr.Side,
			strconv.FormatInt(tr.GnotAmount, 10),
			strconv.FormatInt(tr.TokenAmount, 10),
			strconv.FormatInt(tr.PriceMicro, 10),
			strconv.FormatInt(tr.Height, 10),
		}, "|"))
	}
	return strings.Join(lines, "\n")
}

// Render renders the realm for gnoweb. Only numbers and symbols are
// shown — never user-supplied text.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Xanpad Registry\n\n")
	b.WriteString("Bonding-curve token launcher on Gno.land (Onyx testnet). Launched tokens are real GRC20 coins. Testnet play money only — no value, no promises.\n\n")
	tokensN, tradesN, volume, fees := Stats()
	b.WriteString("Tokens launched: " + strconv.FormatInt(tokensN, 10) + "\n")
	b.WriteString("Pending requests: " + strconv.FormatInt(RequestCount(), 10) + "\n")
	b.WriteString("Trades: " + strconv.FormatInt(tradesN, 10) + "\n")
	b.WriteString("Volume: " + strconv.FormatInt(volume, 10) + " ugnot\n")
	b.WriteString("Fees collected: " + strconv.FormatInt(fees, 10) + " ugnot (1% per trade, split 50/50 creator/platform)\n\n")
	b.WriteString("## Tokens\n\n")
	for _, s := range tokenOrder {
		t := tokens[s]
		st := stats[s]
		price := priceMicroOf(st)
		b.WriteString("- " + t.Symbol + " — price " +
			strconv.FormatInt(price, 10) +
			" micro-ugnot/token — market cap " + strconv.FormatInt(marketCapOf(price), 10) +
			" ugnot\n")
	}
	return b.String()
}
