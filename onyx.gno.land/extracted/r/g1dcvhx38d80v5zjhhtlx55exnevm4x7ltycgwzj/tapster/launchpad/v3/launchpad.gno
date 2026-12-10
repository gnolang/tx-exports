// Package launchpad is Tapster's token factory and bonding curve (v2: adds
// graduation to GnoSwap, see graduate.gno).
//
// One realm, many tokens (unique symbols). Each token is a plain GRC20
// (gno.land/p/nt/grc20/v0) registered in grc20reg so GnoSwap can list it.
//
// Clean-token rules enforced here (D15), by construction:
//   - no blacklist, no pause, no clawback, no set-balance, no transfer tax;
//   - the only Mint call is inside the curve's Buy (and, at graduation, the LP
//     allocation); there is no other exported path to Mint;
//   - fees (1% platform + 0–5% creator, ≤6%) and the 99% anti-snipe tax exist
//     ONLY in Buy/Sell below — never in Transfer;
//   - there is no admin, no withdraw-all, no function that moves the bonding
//     fund, the fee pot or the locked anti-snipe tax out of this realm.
//
// The curve is priced in WUGNOT (spec 8.1, plan A): a realm cannot wrap GNOT
// (wugnot.Deposit asserts an origin call), so buyers wrap + approve in the same
// Adena signature and Buy pulls WUGNOT with TransferFrom.
package launchpad

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/antisnipe/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/curve/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/fees/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/taxpolicy/v0"
)

const (
	Decimals       = 6
	maxNameLen     = 40
	maxURLLen      = 200
	maxHoldersScan = 1000

	// EstGraduationCostUgnot is the WUGNOT estimate for 100 GNS + 5% buffer,
	// measured with router.DrySwapRoute on Onyx (2026-12-09). The real
	// Graduate must read the live quote; this is only used for previews.
	EstGraduationCostUgnot = int64(25_891_758)
)

// Status values.
const (
	StatusBonding   = "bonding"
	StatusFull      = "full"      // curve full, waiting for graduation
	StatusGraduated = "graduated" // reserved: set by the GnoSwap graduation (spike)
)

// Links are the social links stored on-chain (D6).
type Links struct {
	X        string
	Telegram string
	Website  string
}

// Launch is one token launched through Tapster.
type Launch struct {
	Symbol      string
	Name        string
	ImageURI    string
	Links       Links
	Creator     address
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	Params      curve.Params
	Sold        int64 // tokens sold on the curve (base units)
	FeePot      int64 // 1% platform fees (+ rounding dust): pays graduation first (D27)
	SnipeLocked int64 // anti-snipe excess, locked forever (never paid out)
	CreatorPaid int64 // creator tax paid out so far
	Tax         *taxpolicy.Policy
	Window      antisnipe.Window
	LaunchedAt  int64
	Status      string
	Trades      int64
	holders     *avl.Tree // address -> struct{}{} (bonding buyers)

	// Set at graduation (graduate.gno).
	Graduation GraduationRecord
}

var (
	launches *avl.Tree // symbol -> *Launch
	order    []string  // launch order, for listing
	nextID   seqid.ID

	realmPath string // this realm's package path (grc20reg key prefix)
	realmAddr address
)

func init(cur realm) {
	launches = avl.NewTree()
	realmPath = cur.PkgPath()
	realmAddr = cur.Address()
}

func assert(cond bool, msg string) {
	if !cond {
		panic("tapster: " + msg)
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

func mustGet(symbol string) *Launch {
	t, ok := launches.Get(symbol).(*Launch)
	assert(ok, "unknown token "+symbol)
	return t
}

func now() int64 { return time.Now().Unix() }

// validSymbol: ^[A-Z][A-Z0-9]{1,9}$. The symbol ends up in token keys (realm.SYMBOL),
// GnoSwap pool paths (a:b:fee), gnoweb URLs (:token/SYMBOL) and markdown, so '/', ':',
// spaces and markdown characters must never reach it.
func validSymbol(s string) bool {
	if len(s) < 2 || len(s) > 10 || s[0] < 'A' || s[0] > 'Z' {
		return false
	}
	for i := 1; i < len(s); i++ {
		c := s[i]
		if !(c >= 'A' && c <= 'Z') && !(c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

// validName: 1-40 bytes of printable text without characters that change markdown
// or HTML in Render (brackets, pipes, angle brackets, backticks, asterisks, newlines).
func validName(s string) bool {
	if len(s) == 0 || len(s) > maxNameLen {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f || strings.ContainsRune("[]()|<>`*_#\\", r) {
			return false
		}
	}
	return true
}

func validURL(s string) bool {
	if s == "" {
		return true
	}
	if len(s) > maxURLLen || !(strings.HasPrefix(s, "https://") || strings.HasPrefix(s, "http://")) {
		return false
	}
	// No spaces, quotes or markdown/HTML breakers inside a link.
	return !strings.ContainsAny(s, " \"'<>()[]`|\n\r\t")
}

// LaunchToken creates a token on the bonding curve. The caller is the creator.
// devBuyWugnot > 0 makes the creator's first buy inside the SAME transaction,
// before anyone else can buy (anti-snipe, D12). The creator must have approved
// this realm for devBuyWugnot WUGNOT beforehand (same Adena signature).
// demo=true uses the symbolic demo-v1 curve (refused on mainnet, D26).
func LaunchToken(cur realm, name, symbol, imageURI, xURL, telegramURL, websiteURL string,
	creatorTaxBps int, devBuyWugnot int64, demo bool) string {
	creator := cur.Previous().Address()
	assert(validName(name), "name must be 1-40 characters of plain text")
	assert(validSymbol(symbol), "symbol must be 2-10 characters: A-Z then A-Z or 0-9")
	assert(!launches.Has(symbol), "symbol already used: "+symbol)
	assert(validURL(imageURI) && validURL(xURL) && validURL(telegramURL) && validURL(websiteURL), "links must be http(s) URLs ≤200 chars")
	checkErr(fees.ValidateCreatorBps(creatorTaxBps))

	params := curve.MainnetV1()
	if demo {
		params = curve.DemoV1()
	}
	checkErr(curve.Validate(params, runtime.ChainID()))

	tok, ledger := grc20.NewToken(name, symbol, Decimals, nextID.Next(), cur)
	grc20reg.Register(cross(cur), tok, "")

	t := &Launch{
		Symbol:   symbol,
		Name:     name,
		ImageURI: imageURI,
		Links:    Links{X: xURL, Telegram: telegramURL, Website: websiteURL},
		Creator:  creator,
		Token:    tok,
		ledger:   ledger,
		Params:   params,
		Tax:      taxpolicy.New(creatorTaxBps, now()),
		Window: antisnipe.Window{
			LaunchHeight: runtime.ChainHeight(),
			Blocks:       antisnipe.DefaultBlocks,
			Creator:      creator,
		},
		LaunchedAt: now(),
		Status:     StatusBonding,
		holders:    avl.NewTree(),
	}
	launches.Set(symbol, t)
	order = append(order, symbol)

	chain.Emit("Launch",
		"symbol", symbol,
		"creator", creator.String(),
		"curve", params.Version,
		"creatorTaxBps", strconv.Itoa(creatorTaxBps),
	)

	if devBuyWugnot > 0 {
		buy(cur, t, creator, devBuyWugnot, 0)
	}
	return symbol
}

// Buy spends up to wugnotIn WUGNOT (gross, fees included) on the curve.
// The buyer must have approved this realm for wugnotIn on wugnot.
func Buy(cur realm, symbol string, wugnotIn, minTokensOut int64) int64 {
	t := mustGet(symbol)
	return buy(cur, t, cur.Previous().Address(), wugnotIn, minTokensOut)
}

func grossFor(net int64, bps int, snipe bool) int64 {
	if !snipe {
		return fees.GrossForNet(net, bps)
	}
	g := (net*fees.BPS + (fees.BPS - fees.AntiSnipeBps) - 1) / (fees.BPS - fees.AntiSnipeBps)
	for fees.Take(g, bps, true).Net < net {
		g++
	}
	return g
}

func buy(cur realm, t *Launch, buyer address, wugnotIn, minTokensOut int64) int64 {
	assert(t.Status == StatusBonding, "curve is not open for buys ("+t.Status+")")
	assert(wugnotIn > 0, "amount must be positive")

	ts := now()
	t.Tax.Settle(ts)
	bps := t.Tax.Current(ts)
	snipe := t.Window.Applies(buyer, runtime.ChainHeight())

	split := fees.Take(wugnotIn, bps, snipe)
	out, used, err := curve.BuyQuote(t.Params, t.Sold, split.Net)
	checkErr(err)
	if curve.IsFull(t.Params, t.Sold+out) && used < split.Net {
		// Capped at the end of the curve: only charge what is needed.
		gross := grossFor(used, bps, snipe)
		if gross < wugnotIn {
			split = fees.Take(gross, bps, snipe)
		}
	}
	assert(out >= minTokensOut, "slippage: got "+strconv.FormatInt(out, 10)+" tokens, below minimum")
	dust := split.Net - used // ≤ 1 ugnot of rounding; goes to the fee pot

	self := cur.Address()
	wugnot.TransferFrom(cross(cur), buyer, self, split.Gross)
	if split.Creator > 0 {
		wugnot.Transfer(cross(cur), t.Creator, split.Creator)
		t.CreatorPaid += split.Creator
	}
	checkErr(t.ledger.Mint(buyer, out))

	t.Sold += out
	t.FeePot += split.Platform + dust
	t.SnipeLocked += split.Snipe
	t.Trades++
	t.holders.Set(buyer.String(), struct{}{})
	if curve.IsFull(t.Params, t.Sold) {
		t.Status = StatusFull
	}

	chain.Emit("Buy",
		"symbol", t.Symbol,
		"buyer", buyer.String(),
		"gross", strconv.FormatInt(split.Gross, 10),
		"tokens", strconv.FormatInt(out, 10),
		"platform", strconv.FormatInt(split.Platform, 10),
		"creator", strconv.FormatInt(split.Creator, 10),
		"snipe", strconv.FormatInt(split.Snipe, 10),
	)
	return out
}

// Sell returns tokens to the curve for WUGNOT (net of fees).
// Sells are always possible while the curve is open: no state blocks a sell
// except slippage (minWugnotOut) and the seller's own balance.
func Sell(cur realm, symbol string, tokenAmount, minWugnotOut int64) int64 {
	t := mustGet(symbol)
	seller := cur.Previous().Address()
	assert(t.Status != StatusGraduated, "token graduated: trade it on GnoSwap")
	assert(tokenAmount > 0, "amount must be positive")

	ts := now()
	t.Tax.Settle(ts)
	bps := t.Tax.Current(ts)

	gross, err := curve.SellQuote(t.Params, t.Sold, tokenAmount)
	checkErr(err)
	split := fees.Take(gross, bps, false)
	assert(split.Net >= minWugnotOut, "slippage: WUGNOT out below minimum")

	// The seller's own sell: tokens go back to the curve (burned from the
	// seller's balance with their authorisation as the caller of Sell).
	checkErr(t.ledger.Burn(seller, tokenAmount))
	t.Sold -= tokenAmount
	t.FeePot += split.Platform
	t.Trades++
	if t.Status == StatusFull && !curve.IsFull(t.Params, t.Sold) {
		t.Status = StatusBonding
	}

	if split.Creator > 0 {
		wugnot.Transfer(cross(cur), t.Creator, split.Creator)
		t.CreatorPaid += split.Creator
	}
	if split.Net > 0 {
		wugnot.Transfer(cross(cur), seller, split.Net)
	}

	chain.Emit("Sell",
		"symbol", t.Symbol,
		"seller", seller.String(),
		"tokens", strconv.FormatInt(tokenAmount, 10),
		"gross", strconv.FormatInt(gross, 10),
		"net", strconv.FormatInt(split.Net, 10),
	)
	return split.Net
}

// RequestTaxChange: creator only. Decrease = immediate; increase = 24h delay;
// one request per 24h; history is public (D10).
func RequestTaxChange(cur realm, symbol string, newBps int) {
	t := mustGet(symbol)
	assert(cur.Previous().Address() == t.Creator, "only the creator can change the tax")
	from := t.Tax.Current(now())
	checkErr(t.Tax.Request(newBps, now()))
	chain.Emit("TaxChange", "symbol", symbol, "from", strconv.Itoa(from), "to", strconv.Itoa(newBps))
}

// ApplyPendingTax applies a due tax increase. Anyone can call it.
func ApplyPendingTax(cur realm, symbol string) {
	t := mustGet(symbol)
	checkErr(t.Tax.Apply(now()))
	chain.Emit("TaxApplied", "symbol", symbol, "bps", strconv.Itoa(t.Tax.Current(now())))
}

// LockTaxForever freezes the creator tax (creator only). Graduation also locks
// it automatically (Q1 default (a)).
func LockTaxForever(cur realm, symbol string) {
	t := mustGet(symbol)
	assert(cur.Previous().Address() == t.Creator, "only the creator can lock the tax")
	t.Tax.Lock(now())
	chain.Emit("TaxLocked", "symbol", symbol)
}

func runtimeHeight() int64 { return runtime.ChainHeight() }
