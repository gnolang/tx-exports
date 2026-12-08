// Package erase_launchpad_v2 is Erase Launchpad (v2), a bonding-curve token
// launcher (pump.fun-style) for the Gnome Tavern Hackathon
// (Onyx testnet only — play money, no value).
//
// Anyone can launch a token for a small creation fee; anyone can buy
// and sell it against a constant-product bonding curve with virtual
// reserves (30 GNOT + 1,000,000,000 tokens). The price is set by the
// curve, so every token is tradable from the first block — no
// liquidity pool to seed, no counterparty needed.
//
// A single realm holds every token as an internal ledger (Gno cannot
// deploy realms dynamically, so there is no per-token realm). Tokens
// are whole units (0 decimals) and live only in this realm's ledger:
// they are not GRC20 coins and cannot leave the realm. That is a
// deliberate v1 trade-off, stated in the README.
//
// Pricing follows the constant-product formula, the same shape as
// TavernSwap:
//
//	out = in*reserveOut / (reserveIn + in)
//
// A 1% fee is charged on every trade and split 50/50: half to the
// token creator (claimable per token), half to the platform keeper
// (claimable globally). The fee is taken off the top, so the curve
// itself is fee-free and a full round trip (buy then immediately
// sell the same tokens) returns the input minus the two 1% fees.
//
// Integer safety: tokens are whole units and the virtual reserves
// keep every intermediate product below 1e18 (maxTradeIn 1e9 times
// max reserve 1e9), far from int64 overflow; getAmountOut still
// guards the product explicitly and panics instead of wrapping.
// Amounts here are testnet-scale.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Every state-changing entry requires cur.Previous().IsUserCall()
//     and reads payment only from unsafe.OriginSend() (GNOT).
//   - Sells move internal ledger balances only; GNOT leaves the
//     realm only through sendGnot, after all state is updated.
//   - Getters return values/copies, never pointers to internal
//     state. Render shows only numbers and token IDs — never
//     user-supplied text.
package erase_launchpad_v2

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Launcher parameters.
const (
	totalSupply    = int64(1000000000) // 1,000,000,000 whole-unit tokens per launch
	virtualGnot    = int64(30000000)   // 30 GNOT virtual reserve (pricing only)
	virtualTokens  = int64(1000000000) // virtual token reserve == supply at launch
	creationFee    = int64(10000)      // 0.01 GNOT to launch a token
	feeBps         = int64(100)        // 1% trade fee (100 bps)
	minBuyIn       = int64(1000)       // 0.001 GNOT
	maxTradeIn     = int64(1000000000) // 1,000 GNOT per buy / 1e9 tokens per sell
	maxHistory     = 50                // price points kept per token
	maxTrades      = 100               // trade events kept (ring buffer)
	maxImageURLLen = 500               // max image URL length
	maxInt64       = int64(9223372036854775807)
)

// Token is one launched token and its curve state.
type Token struct {
	ID            string
	Name          string
	Symbol        string
	Description   string
	ImageURL      string // token image URL ("" if none), set at launch or by the creator
	Creator       address
	CreatedHeight int64
	PoolGnot      int64 // real GNOT backing the curve (excludes accrued fees)
	TokenReserve  int64 // tokens still in the curve pool
	CreatorFees   int64 // accrued creator fees, ugnot (claimable)
	Trades        int64
	VolumeGnot    int64   // GNOT moved through this token (buys in + sells out)
	PriceHistory  []int64 // priceMicro after each trade, oldest first, max 50
}

// Trade is one recorded Buy or Sell, kept in a bounded ring
// buffer (last maxTrades events, oldest first in storage).
type Trade struct {
	Trader      address // buyer (buy) or seller (sell)
	TokenID     string
	Side        string // "buy" or "sell"
	GnotAmount  int64  // ugnot in for buys (amount sent); gross ugnot out for sells (before fee)
	TokenAmount int64  // tokens out for buys; tokens in for sells
	PriceMicro  int64  // price (micro-ugnot/token) right after the trade
	Height      int64  // block height of the trade
}

var (
	keeper       address
	nextID       int64 = 1
	tokens       map[string]*Token
	order        []string // token IDs in creation order
	balances     map[string]map[address]int64
	platformFees int64
	totalTrades  int64
	totalVolume  int64
	totalFees    int64
	trades       []Trade // trade events, oldest first, capped at maxTrades
)

func init(cur realm) {
	keeper = cur.Previous().Address()
	tokens = make(map[string]*Token)
	balances = make(map[string]map[address]int64)
}

// getAmountOut prices a trade: constant product, fee-free curve.
// It panics on a non-positive input, an oversized input, an empty
// pool, or an intermediate product that would overflow int64.
func getAmountOut(amountIn, reserveIn, reserveOut int64) int64 {
	if amountIn <= 0 {
		panic("trade amount must be positive")
	}
	if amountIn > maxTradeIn {
		panic("trade amount too large")
	}
	if reserveIn <= 0 || reserveOut <= 0 {
		panic("pool is empty")
	}
	if amountIn > maxInt64/reserveOut {
		panic("trade too large for the pool")
	}
	return amountIn * reserveOut / (reserveIn + amountIn)
}

// priceMicroOf returns the price of one whole token in ugnot, scaled
// by 1e6 (so the initial price reads 30000 = 0.03 ugnot/token).
func priceMicroOf(gnotReserve, tokenReserve int64) int64 {
	if tokenReserve <= 0 {
		return 0
	}
	if gnotReserve > maxInt64/1000000 {
		panic("price overflow")
	}
	return gnotReserve * 1000000 / tokenReserve
}

// mustToken returns the token or panics.
func mustToken(tokenID string) *Token {
	t := tokens[tokenID]
	if t == nil {
		panic("token not found")
	}
	return t
}

// recordPrice appends the current price to the token's history,
// keeping only the last maxHistory points.
func recordPrice(t *Token) {
	t.PriceHistory = append(t.PriceHistory, priceMicroOf(virtualGnot+t.PoolGnot, t.TokenReserve))
	if len(t.PriceHistory) > maxHistory {
		t.PriceHistory = t.PriceHistory[len(t.PriceHistory)-maxHistory:]
	}
}

// validImageURL checks an image URL: https only, at most 500
// characters, no whitespace, no "|" (it would break the pipe-delimited
// GetToken format), and either a Vercel Blob host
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

// recordTrade appends one trade event to the ring buffer, keeping
// only the last maxTrades events. The price is read after the
// trade's state updates, so it is the price right after the trade.
func recordTrade(trader address, tokenID, side string, gnotAmount, tokenAmount int64) {
	t := mustToken(tokenID)
	trades = append(trades, Trade{
		Trader:      trader,
		TokenID:     tokenID,
		Side:        side,
		GnotAmount:  gnotAmount,
		TokenAmount: tokenAmount,
		PriceMicro:  priceMicroOf(virtualGnot+t.PoolGnot, t.TokenReserve),
		Height:      runtime.ChainHeight(),
	})
	if len(trades) > maxTrades {
		trades = trades[len(trades)-maxTrades:]
	}
}

// sendGnot pays ugnot from the realm. Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// CreateToken launches a new token for exactly the creation fee.
// The symbol is uppercased and must be unique. imageURL is the
// token's image ("" for none); a non-empty value must pass
// validImageURL. Returns the token ID.
func CreateToken(cur realm, name, symbol, description, imageURL string) string {
	if !cur.Previous().IsUserCall() {
		panic("CreateToken must be called directly by a user")
	}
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
	for _, id := range order {
		if tokens[id].Symbol == symbol {
			panic("symbol is already taken")
		}
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != creationFee {
		panic("send exactly 10000 ugnot (0.01 GNOT) to launch a token")
	}
	caller := cur.Previous().Address()
	id := strconv.FormatInt(nextID, 10)
	nextID++
	t := &Token{
		ID:            id,
		Name:          name,
		Symbol:        symbol,
		Description:   description,
		ImageURL:      imageURL,
		Creator:       caller,
		CreatedHeight: runtime.ChainHeight(),
		PoolGnot:      0,
		TokenReserve:  virtualTokens,
		PriceHistory:  []int64{priceMicroOf(virtualGnot, virtualTokens)},
	}
	tokens[id] = t
	order = append(order, id)
	balances[id] = make(map[address]int64)
	platformFees += creationFee
	totalFees += creationFee
	return id
}

// Buy swaps sent GNOT for tokens at the curve price. minOut is
// slippage protection: the buy panics if it would return less.
// Returns the tokens received.
func Buy(cur realm, tokenID string, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Buy must be called directly by a user")
	}
	t := mustToken(tokenID)
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	amountIn := sent.AmountOf("ugnot")
	if amountIn < minBuyIn || amountIn > maxTradeIn {
		panic("buy between 1000 and 1000000000 ugnot (0.001-1000 GNOT)")
	}
	fee := amountIn * feeBps / 10000
	creatorFee := fee / 2
	platformFee := fee - creatorFee
	effectiveIn := amountIn - fee
	tokensOut := getAmountOut(effectiveIn, virtualGnot+t.PoolGnot, t.TokenReserve)
	if tokensOut <= 0 {
		panic("buy returns no tokens")
	}
	if tokensOut < minOut {
		panic("slippage: output below minOut")
	}
	caller := cur.Previous().Address()
	t.PoolGnot += effectiveIn
	t.TokenReserve -= tokensOut
	t.CreatorFees += creatorFee
	platformFees += platformFee
	balances[tokenID][caller] += tokensOut
	t.Trades++
	t.VolumeGnot += amountIn
	totalTrades++
	totalVolume += amountIn
	totalFees += fee
	recordPrice(t)
	recordTrade(caller, tokenID, "buy", amountIn, tokensOut)
	return tokensOut
}

// Sell swaps tokens back for GNOT at the curve price. minOut is
// slippage protection: the sell panics if it would return less.
// Returns the net GNOT received (after the 1% fee).
func Sell(cur realm, tokenID string, amountIn, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Sell must be called directly by a user")
	}
	t := mustToken(tokenID)
	if amountIn <= 0 || amountIn > maxTradeIn {
		panic("sell between 1 and 1000000000 tokens")
	}
	caller := cur.Previous().Address()
	if balances[tokenID][caller] < amountIn {
		panic("not enough tokens to sell")
	}
	grossOut := getAmountOut(amountIn, t.TokenReserve, virtualGnot+t.PoolGnot)
	fee := grossOut * feeBps / 10000
	creatorFee := fee / 2
	platformFee := fee - creatorFee
	netOut := grossOut - fee
	if netOut <= 0 {
		panic("sell returns no GNOT")
	}
	if netOut < minOut {
		panic("slippage: output below minOut")
	}
	if grossOut > t.PoolGnot {
		panic("sell exceeds pool backing")
	}
	balances[tokenID][caller] -= amountIn
	t.TokenReserve += amountIn
	t.PoolGnot -= grossOut
	t.CreatorFees += creatorFee
	platformFees += platformFee
	t.Trades++
	t.VolumeGnot += grossOut
	totalTrades++
	totalVolume += grossOut
	totalFees += fee
	sendGnot(cur, caller, netOut)
	recordPrice(t)
	recordTrade(caller, tokenID, "sell", grossOut, amountIn)
	return netOut
}

// SetImage sets a token's image URL. Only the token creator can
// call it. The URL must pass validImageURL.
func SetImage(cur realm, tokenID, imageURL string) {
	if !cur.Previous().IsUserCall() {
		panic("SetImage must be called directly by a user")
	}
	t := mustToken(tokenID)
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
func ClearImage(cur realm, tokenID string) {
	if !cur.Previous().IsUserCall() {
		panic("ClearImage must be called directly by a user")
	}
	t := mustToken(tokenID)
	caller := cur.Previous().Address()
	if caller != t.Creator {
		panic("only the token creator can clear its image")
	}
	t.ImageURL = ""
}

// ClaimCreatorFees pays the caller's accrued creator fees for one
// token. Only the token creator can call it.
func ClaimCreatorFees(cur realm, tokenID string) int64 {
	if !cur.Previous().IsUserCall() {
		panic("ClaimCreatorFees must be called directly by a user")
	}
	t := mustToken(tokenID)
	caller := cur.Previous().Address()
	if caller != t.Creator {
		panic("only the token creator can claim creator fees")
	}
	amount := t.CreatorFees
	if amount <= 0 {
		panic("no creator fees to claim")
	}
	t.CreatorFees = 0
	sendGnot(cur, caller, amount)
	return amount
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

// TokenCount returns the number of launched tokens.
func TokenCount() int64 { return int64(len(order)) }

// BalanceOf returns one address's balance of one token.
func BalanceOf(tokenID string, addr address) int64 {
	mustToken(tokenID)
	return balances[tokenID][addr]
}

// Keeper returns the keeper address (the deployer).
func Keeper() address { return keeper }

// PlatformFees returns the accrued, unclaimed platform fees (ugnot).
func PlatformFees() int64 { return platformFees }

// CreatorFees returns one token's accrued, unclaimed creator fees (ugnot).
func CreatorFees(tokenID string) int64 { return mustToken(tokenID).CreatorFees }

// Price returns the current price of one whole token in ugnot,
// scaled by 1e6 (initial price: 30000 = 0.03 ugnot/token).
func Price(tokenID string) int64 {
	t := mustToken(tokenID)
	return priceMicroOf(virtualGnot+t.PoolGnot, t.TokenReserve)
}

// MarketCap returns the token's market cap in ugnot
// (price per token x total supply).
func MarketCap(tokenID string) int64 {
	t := mustToken(tokenID)
	gnotReserve := virtualGnot + t.PoolGnot
	if gnotReserve > maxInt64/totalSupply {
		panic("market cap overflow")
	}
	return gnotReserve * totalSupply / t.TokenReserve
}

// QuoteBuy previews a buy: tokens received and fee charged (ugnot).
func QuoteBuy(tokenID string, amountIn int64) (tokensOut, fee int64) {
	t := mustToken(tokenID)
	if amountIn < minBuyIn || amountIn > maxTradeIn {
		panic("quote between 1000 and 1000000000 ugnot")
	}
	fee = amountIn * feeBps / 10000
	tokensOut = getAmountOut(amountIn-fee, virtualGnot+t.PoolGnot, t.TokenReserve)
	return tokensOut, fee
}

// QuoteSell previews a sell: gross GNOT out, fee, and net GNOT out.
func QuoteSell(tokenID string, amountIn int64) (grossOut, fee, netOut int64) {
	t := mustToken(tokenID)
	if amountIn <= 0 || amountIn > maxTradeIn {
		panic("quote between 1 and 1000000000 tokens")
	}
	grossOut = getAmountOut(amountIn, t.TokenReserve, virtualGnot+t.PoolGnot)
	fee = grossOut * feeBps / 10000
	netOut = grossOut - fee
	return grossOut, fee, netOut
}

// Stats returns cumulative (tokens launched, trades, volume in ugnot,
// fees collected in ugnot).
func Stats() (tokensLaunched, trades, volumeGnot, fees int64) {
	return int64(len(order)), totalTrades, totalVolume, totalFees
}

// holderCount counts addresses holding a positive balance of a token.
func holderCount(tokenID string) int64 {
	var n int64
	for _, b := range balances[tokenID] {
		if b > 0 {
			n++
		}
	}
	return n
}

// formatToken renders one token as a pipe-delimited line for the
// frontend. Fields (16 total, index in brackets):
// id[0]|name[1]|symbol[2]|description[3]|creator[4]|createdHeight[5]|
// poolGnot[6]|tokenReserve[7]|priceMicro[8]|marketCapUgnot[9]|
// trades[10]|volumeGnot[11]|holders[12]|creatorFees[13]|
// priceHistoryCSV[14]|imageURL[15] ("" when the token has no image)
func formatToken(t *Token) string {
	var hist strings.Builder
	for i, p := range t.PriceHistory {
		if i > 0 {
			hist.WriteString(",")
		}
		hist.WriteString(strconv.FormatInt(p, 10))
	}
	parts := []string{
		t.ID,
		t.Name,
		t.Symbol,
		t.Description,
		t.Creator.String(),
		strconv.FormatInt(t.CreatedHeight, 10),
		strconv.FormatInt(t.PoolGnot, 10),
		strconv.FormatInt(t.TokenReserve, 10),
		strconv.FormatInt(priceMicroOf(virtualGnot+t.PoolGnot, t.TokenReserve), 10),
		strconv.FormatInt(MarketCap(t.ID), 10),
		strconv.FormatInt(t.Trades, 10),
		strconv.FormatInt(t.VolumeGnot, 10),
		strconv.FormatInt(holderCount(t.ID), 10),
		strconv.FormatInt(t.CreatorFees, 10),
		hist.String(),
		t.ImageURL,
	}
	return strings.Join(parts, "|")
}

// GetToken returns one token as a pipe-delimited line (see
// formatToken for the field order).
func GetToken(tokenID string) string { return formatToken(mustToken(tokenID)) }

// ListTokens returns every token, newest first, one pipe-delimited
// line per token.
func ListTokens() string {
	lines := make([]string, 0, len(order))
	for i := len(order) - 1; i >= 0; i-- {
		lines = append(lines, formatToken(tokens[order[i]]))
	}
	return strings.Join(lines, "\n")
}

// RecentTrades returns the last trades, newest first, one
// pipe-delimited line per trade. Fields per line (7 total):
// trader[0]|tokenID[1]|side[2] ("buy" or "sell")|gnotAmount[3]|
// tokenAmount[4]|priceMicro[5]|height[6]. gnotAmount is the ugnot
// sent for buys and the gross ugnot out (before the 1% fee) for
// sells; tokenAmount is the tokens out for buys and the tokens in
// for sells. Returns "" when there are no trades yet.
func RecentTrades() string {
	lines := make([]string, 0, len(trades))
	for i := len(trades) - 1; i >= 0; i-- {
		tr := trades[i]
		lines = append(lines, strings.Join([]string{
			tr.Trader.String(),
			tr.TokenID,
			tr.Side,
			strconv.FormatInt(tr.GnotAmount, 10),
			strconv.FormatInt(tr.TokenAmount, 10),
			strconv.FormatInt(tr.PriceMicro, 10),
			strconv.FormatInt(tr.Height, 10),
		}, "|"))
	}
	return strings.Join(lines, "\n")
}

// Render renders the realm for gnoweb. Only numbers and token IDs
// are shown — never user-supplied text.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Erase Launchpad\n\n")
	b.WriteString("Bonding-curve token launcher on Gno.land (Onyx testnet). Testnet play money only — no value, no promises.\n\n")
	tokensN, trades, volume, fees := Stats()
	b.WriteString("Tokens launched: " + strconv.FormatInt(tokensN, 10) + "\n")
	b.WriteString("Trades: " + strconv.FormatInt(trades, 10) + "\n")
	b.WriteString("Volume: " + strconv.FormatInt(volume, 10) + " ugnot\n")
	b.WriteString("Fees collected: " + strconv.FormatInt(fees, 10) + " ugnot (1%, split 50/50 creator/platform)\n\n")
	b.WriteString("## Tokens\n\n")
	for _, id := range order {
		t := tokens[id]
		b.WriteString("- #" + t.ID + " — price " +
			strconv.FormatInt(priceMicroOf(virtualGnot+t.PoolGnot, t.TokenReserve), 10) +
			" micro-ugnot/token — market cap " + strconv.FormatInt(MarketCap(id), 10) +
			" ugnot — " + strconv.FormatInt(t.Trades, 10) + " trades\n")
	}
	return b.String()
}
