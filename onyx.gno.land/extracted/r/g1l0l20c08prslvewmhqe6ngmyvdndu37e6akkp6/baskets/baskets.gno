// Package baskets is the MaxxBaskets vault realm: oracle-free, in-kind
// index baskets of GRC20 tokens. One basket = one GRC20 share token; a
// share is minted only against the deposit of the exact pro-rata mix of
// the basket's constituent tokens, and burned only against the payment of
// the mix back, so no price feed is ever needed.
//
// SECURITY: testnet demo, mock tokens only, not audited. The vault never
// prices anything; it only moves the tracked pro-rata mix, rounding
// deposits up and redemptions down so rounding always favours the vault
// (see p/basketmath for the exact arithmetic).
package baskets

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1l0l20c08prslvewmhqe6ngmyvdndu37e6akkp6/basketmath"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/fqname/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// ShareDecimals is the decimals of every basket share token.
const ShareDecimals = 6

// shareScale is 10^ShareDecimals, the raw share units of one whole share.
const shareScale int64 = 1_000_000

// MinBasketSupply is the smallest share supply a partial redemption may
// leave standing (one whole share). A redemption may leave zero (the
// basket is fully redeemed, holdings are exactly zero and the next deposit
// is priced by the units table again) but never strictly between zero and
// this: such dust makes the next pro-rata deposit rounding heavy enough
// to hurt the remaining shareholders.
const MinBasketSupply int64 = shareScale

// MaxDepositFeeBps is the largest deposit fee a creator may set: 10%
// of the shares minted by a deposit, so a depositor always keeps at
// least 90% of what they pay for.
const MaxDepositFeeBps int64 = 1000

// MaxConstituents is the largest number of constituents a basket may
// be created with. The demo universe has seven stock tokens; eight
// leaves room for one share-token constituent before the cap.
const MaxConstituents = 8

// maxSupplyHistory caps the per-basket supply-trend window shown on
// the pages; older points drop off the head.
const maxSupplyHistory = 16

// Constituent is one token of a basket's mix: the grc20reg key of the
// token and the raw token units one whole share is created against.
type Constituent struct {
	TokenKey string
	Units    int64
}

var (
	// realmPath is this realm's package path, captured in init; the prefix
	// of every share token's registry key.
	realmPath string

	// nextBasketID numbers baskets; avl keys are its zero-padded decimal.
	nextBasketID uint64

	// nextShareTokenID feeds every share token a distinct sequence id.
	nextShareTokenID seqid.ID

	// baskets maps paddedKey(id) -> *basket.
	baskets avl.Tree
)

// basket is one vault: a share token plus the tracked mix backing it.
type basket struct {
	id           uint64
	name         string
	symbol       string
	shareToken   *grc20.Token
	shareLedger  *grc20.PrivateLedger
	constituents []Constituent // creation order; parallel to holdings
	holdings     []int64       // tracked token units held; nil before the first deposit
	creator      address       // may set the deposit fee; receives it
	feeBps       int64         // deposit fee, basis points of the shares minted
	deposits     int64         // completed Deposit actions
	history      []int64       // total supply after each vault action; [0] at creation
}

// activityEntry is one vault action for the web pages' activity feed.
type activityEntry struct {
	Kind     string // "CreateBasket", "Deposit", "Redeem"
	BasketID uint64
	Actor    address
	Shares   int64 // raw share units; 0 for CreateBasket
}

const (
	// maxActivity caps the activity feed; older entries drop off the tail.
	maxActivity = 50

	// maxActivityRows is how many activity rows a page renders.
	maxActivityRows = 25

	// maxHomeBaskets is how many baskets the home page lists: the
	// newest, in creation order. The leaderboard below is built from
	// the same window.
	maxHomeBaskets = 20

	// maxLeaderboardRows is how many rows the home page's leaderboard
	// shows: the best of the newest maxHomeBaskets baskets.
	maxLeaderboardRows = 10
)

var (
	// activity is the most recent vault actions, newest last. Rendered
	// (newest first) on the home page and on each basket's page.
	activity []activityEntry
)

// recordActivity appends an entry to the activity feed, dropping the
// oldest beyond maxActivity.
func recordActivity(kind string, basketID uint64, actor address, shares int64) {
	activity = append(activity, activityEntry{
		Kind:     kind,
		BasketID: basketID,
		Actor:    actor,
		Shares:   shares,
	})
	if len(activity) > maxActivity {
		activity = activity[len(activity)-maxActivity:]
	}
}

func init(cur realm) {
	realmPath = cur.PkgPath()
}

// CreateBasket creates a new basket and its share token, registered in
// grc20reg so anyone can find it by key. Each constituent is passed as a
// "tokenKey:units" string — tokenKey is the grc20reg key of an existing
// token and units the raw token units one whole share is created against
// on the first deposit (units only seed the first deposit; after that the
// live pro-rata mix of the tracked holdings prices every share).
//
// A "tokenKey:units" string (not a Constituent value) because MsgCall
// arguments can only be primitives and variadic strings pass — see
// docs/DEVIATIONS.md #9. Creating needs no balances and no allowances;
// the caller only pays gas. Returns the new basket's id.
func CreateBasket(cur realm, name, symbol string, constituents ...string) uint64 {
	if len(constituents) == 0 {
		panic("baskets: no constituents")
	}

	// The mix is bounded: a basket tracks at most MaxConstituents
	// tokens. Checked before the per-constituent validation so a mix
	// that is too large fails on its size, not on one of its members.
	if len(constituents) > MaxConstituents {
		panic(ufmt.Sprintf("baskets: at most %d constituents, got %d",
			MaxConstituents, len(constituents)))
	}

	// Parse and validate the mix before touching any state.
	parsed := make([]Constituent, len(constituents))
	seen := map[string]bool{}
	for i, s := range constituents {
		c := parseConstituent(s)
		if grc20reg.Get(c.TokenKey) == nil {
			panic("baskets: unknown token: " + c.TokenKey)
		}
		if seen[c.TokenKey] {
			panic("baskets: duplicate token: " + c.TokenKey)
		}
		seen[c.TokenKey] = true
		parsed[i] = c
	}

	// One basket symbol per realm: grc20reg keys are realmPath.symbol.
	if grc20reg.Get(fqname.Construct(realmPath, symbol)) != nil {
		panic("baskets: symbol already used: " + symbol)
	}

	creator := cur.Previous().Address()
	nextBasketID++
	shareToken, shareLedger := grc20.NewToken(name, symbol, ShareDecimals, nextShareTokenID.Next(), cur)
	grc20reg.Register(cross(cur), shareToken, "")

	b := &basket{
		id:           nextBasketID,
		name:         name,
		symbol:       symbol,
		shareToken:   shareToken,
		shareLedger:  shareLedger,
		constituents: parsed,
		creator:      creator,
		history:      []int64{0},
	}
	baskets.Set(paddedKey(b.id), b)
	recordActivity("CreateBasket", b.id, creator, 0)

	chain.Emit("CreateBasket",
		"id", strconv.FormatUint(b.id, 10),
		"symbol", symbol,
		"name", name,
		"creator", creator.String(),
		"constituents", strconv.Itoa(len(parsed)),
	)
	return b.id
}

// SetDepositFee sets the basket's deposit fee, in basis points of the
// shares a deposit mints, paid to the basket's creator. Only the
// creator may call it, and only up to MaxDepositFeeBps; 0 disables the
// fee. The fee applies to future deposits only and never touches the
// tracked mix: a deposit still pulls the exact pro-rata mix for the
// full amount and the supply still grows by the full amount, so the
// holdings/supply ratio — the oracle-free pricing — is unchanged. The
// fee itself is rounded down, so the depositor never pays more than
// feeBps of what they deposit.
func SetDepositFee(cur realm, basketID uint64, bps int64) {
	b := mustGetBasket(basketID)
	caller := cur.Previous().Address()
	if caller.String() != b.creator.String() {
		panic("baskets: only the creator may set the deposit fee")
	}
	if bps < 0 || bps > MaxDepositFeeBps {
		panic(ufmt.Sprintf("baskets: deposit fee must be within 0..%d bps", MaxDepositFeeBps))
	}
	b.feeBps = bps
	baskets.Set(paddedKey(b.id), b)

	chain.Emit("SetDepositFee",
		"basket", strconv.FormatUint(basketID, 10),
		"bps", strconv.FormatInt(bps, 10),
	)
}

// checkMaxFee reverts when the basket's current deposit fee is above
// the depositor's accepted ceiling. The fee is the one slippage-relevant
// parameter of the vault (see docs/DEVIATIONS.md #17): the mix itself is
// exact, so the only thing that can move between a quote and the deposit
// that follows it is the creator's fee — maxFeeBps pins it, and a fee
// raised after the quote cannot silently take more shares than accepted.
func checkMaxFee(b *basket, maxFeeBps int64) {
	if b.feeBps > maxFeeBps {
		panic(ufmt.Sprintf(
			"baskets: deposit fee %d bps exceeds maxFeeBps %d (the creator may have raised the fee after your quote; re-quote and retry with a higher maxFeeBps)",
			b.feeBps, maxFeeBps))
	}
}

// Deposit pulls the exact pro-rata mix of constituent tokens from the
// caller (spending the caller's allowances for this realm) and mints
// amount raw share units to the caller.
//
// The first deposit of a basket is priced by the creation units table:
// ceil(amount * units / shareScale) per constituent, and it must buy at
// least one whole share (MinBasketSupply) — a basket never opens on a
// dust supply, the same floor the redemption rule guards. Every later
// deposit is priced by the live mix: ceil(amount * holdings / supply)
// per constituent, computed by basketmath.DepositAmounts, which also
// refuses an amount so small some constituent would round to zero — a
// deposit must move every token.
//
// maxFeeBps is the depositor's fee ceiling: the deposit reverts when the
// basket's current fee (BasketDepositFeeBps) is above it. Quote first
// (QuoteDeposit, BasketDepositFeeBps), then pass what you accepted; if
// the creator raises the fee in between, the stale maxFeeBps stops the
// deposit instead of the fee silently taking more shares.
//
// Checks, then effects, then interactions: the amount, the fee ceiling,
// the pricing, and every leg's balance and allowance are checked
// (view-only) before the first mutation; the mints and the
// tracked-holdings update then happen before the external pulls, so a
// short leg aborts with nothing moved at all — and on-chain the whole
// message reverts atomically in any case. The vault is all-or-nothing by
// construction.
func Deposit(cur realm, basketID uint64, amount int64, maxFeeBps int64) {
	b := mustGetBasket(basketID)
	if amount <= 0 {
		panic(basketmath.ErrInvalidShares.Error())
	}
	checkMaxFee(b, maxFeeBps)
	depositor := cur.Previous().Address()
	vault := cur.Address()

	supply := b.shareToken.TotalSupply()
	if supply == 0 && amount < MinBasketSupply {
		panic(ufmt.Sprintf(
			"baskets: first deposit must be at least one whole share (%d raw shares), got %d",
			MinBasketSupply, amount))
	}
	amounts := depositAmountsFor(b, amount)

	// Pre-check every leg (view-only reads, no state changes) so a
	// short balance or allowance aborts before anything moves; the
	// pulls below then cannot fail.
	for i, c := range b.constituents {
		token := grc20reg.MustGet(c.TokenKey)
		if token.BalanceOf(depositor) < amounts[i] {
			panic(ufmt.Sprintf("baskets: pull %s: insufficient balance", shortToken(c.TokenKey)))
		}
		if token.Allowance(depositor, vault) < amounts[i] {
			panic(ufmt.Sprintf("baskets: pull %s: insufficient allowance", shortToken(c.TokenKey)))
		}
	}

	// Effects before interactions — the fee is settled in shares: the
	// supply grows by the full amount and the depositor keeps the rest,
	// so the tracked mix always backs every share exactly. The fee is
	// rounded down, and zero mints are skipped.
	feeShares := int64(0)
	if b.feeBps > 0 {
		var err error
		feeShares, err = basketmath.MulDivBps(amount, b.feeBps)
		checkErr(err)
	}
	checkErr(b.shareLedger.Mint(depositor, amount-feeShares))
	if feeShares > 0 {
		checkErr(b.shareLedger.Mint(b.creator, feeShares))
	}

	if b.holdings == nil {
		b.holdings = make([]int64, len(amounts))
	}
	for i, amt := range amounts {
		b.holdings[i] += amt
	}
	b.deposits++
	b.recordSupply()
	baskets.Set(paddedKey(b.id), b)
	recordActivity("Deposit", basketID, depositor, amount-feeShares)

	chain.Emit("Deposit",
		"basket", strconv.FormatUint(basketID, 10),
		"depositor", depositor.String(),
		"shares", strconv.FormatInt(amount, 10),
		"feeShares", strconv.FormatInt(feeShares, 10),
	)

	// Interactions last: pull the priced mix from the depositor. The
	// pre-checks above make a failure here unreachable; the panic
	// stays as the guard of last resort.
	for i, c := range b.constituents {
		teller := grc20reg.MustGet(c.TokenKey).RealmTeller(0, cur)
		if err := teller.TransferFrom(0, cur, depositor, vault, amounts[i]); err != nil {
			panic(ufmt.Sprintf("baskets: pull %s: %s", shortToken(c.TokenKey), err.Error()))
		}
	}
}

// depositAmountsFor is the deposit pricing core shared by Deposit and
// QuoteDeposit: the creation units table before the first deposit
// (units >= 1 and amount >= 1, so every ceil is at least 1), else the
// live pro-rata mix, which also refuses a zero-rounded leg.
func depositAmountsFor(b *basket, amount int64) []int64 {
	supply := b.shareToken.TotalSupply()
	if supply == 0 {
		amounts := make([]int64, len(b.constituents))
		for i, c := range b.constituents {
			amt, err := basketmath.MulDivCeil(amount, c.Units, shareScale)
			checkErr(err)
			amounts[i] = amt
		}
		return amounts
	}
	amounts, err := basketmath.DepositAmounts(amount, supply, b.holdings)
	checkErr(err)
	return amounts
}

// DepositBest deposits as many shares as the caller's constituent
// balances allow — no amount to choose, no math to do. It reads the
// caller's balances (a view-only cross-realm call, no state changes)
// and computes the exact largest deposit that fits every balance at
// once, via basketmath.MaxDepositShares; there is no rounding trap,
// because the pull for N shares fits a balance exactly when N is at
// or below that bound. Allowances must still cover the pull (approve
// at least what you are willing to deposit); a short allowance aborts
// as with Deposit. Aborts when the balances allow no shares at all;
// on a fresh basket the first-deposit minimum of one whole share
// applies as usual. maxFeeBps is the same fee ceiling Deposit takes:
// the call reverts when the basket's current fee is above it, before
// any balance is read. Returns the shares minted to the caller, net
// of the deposit fee.
func DepositBest(cur realm, basketID uint64, maxFeeBps int64) int64 {
	b := mustGetBasket(basketID)
	checkMaxFee(b, maxFeeBps)
	depositor := cur.Previous().Address()

	balances := make([]int64, len(b.constituents))
	for i, c := range b.constituents {
		balances[i] = grc20reg.MustGet(c.TokenKey).BalanceOf(depositor)
	}

	// Before the first deposit the units table is the price: pass it
	// as holdings with a supply of exactly one whole share — the same
	// bound the live mix gives once deposits exist.
	pricing := b.holdings
	supply := b.shareToken.TotalSupply()
	if supply == 0 {
		pricing = make([]int64, len(b.constituents))
		for i, c := range b.constituents {
			pricing[i] = c.Units
		}
		supply = shareScale
	}

	amount, err := basketmath.MaxDepositShares(balances, pricing, supply)
	checkErr(err)
	if amount <= 0 {
		panic("baskets: balances allow no shares")
	}

	Deposit(cur, basketID, amount, maxFeeBps)
	feeShares, err := basketmath.MulDivBps(amount, b.feeBps)
	checkErr(err)
	return amount - feeShares
}

// Redeem burns shares raw share units of the caller and pays the exact
// pro-rata mix back out: floor(shares * holdings / supply) per
// constituent, computed by basketmath.RedeemAmounts, which also refuses a
// redemption so small some constituent would round to zero — the mix must
// move whole or the redemption is rejected, so dust cannot strand a token
// inside a fully-redeemed basket. A redemption may not leave the supply
// strictly between zero and MinBasketSupply.
//
// Checks, then effects, then interactions: the amounts and the supply
// floor are checked, then the burn and the tracked-holdings update
// happen, and only then are the payouts sent. A short share balance
// aborts at the burn, before anything moves.
func Redeem(cur realm, basketID uint64, shares int64) {
	b := mustGetBasket(basketID)
	redeemer := cur.Previous().Address()
	supply := b.shareToken.TotalSupply()

	amounts, err := basketmath.RedeemAmounts(shares, supply, b.holdings)
	checkErr(err)
	checkErr(basketmath.CheckMinSupply(supply-shares, MinBasketSupply))

	// Effects before interactions — burn the shares and update the
	// tracked mix first.
	if err := b.shareLedger.Burn(redeemer, shares); err != nil {
		panic("baskets: burn shares: " + err.Error())
	}
	for i := range b.holdings {
		b.holdings[i] -= amounts[i]
	}
	if supply-shares == 0 {
		// Fully redeemed: holdings are exactly zero again; reset so the
		// next deposit is priced by the units table cleanly.
		b.holdings = nil
	}
	b.recordSupply()
	baskets.Set(paddedKey(b.id), b)
	recordActivity("Redeem", basketID, redeemer, shares)

	chain.Emit("Redeem",
		"basket", strconv.FormatUint(basketID, 10),
		"redeemer", redeemer.String(),
		"shares", strconv.FormatInt(shares, 10),
	)

	// Interactions last — pay the mix out. The vault's balances cover
	// the tracked holdings by construction (pulls add exactly the
	// tracked amounts, direct gifts only add), so a failure here is
	// unreachable; the panic stays as the guard of last resort.
	for i, c := range b.constituents {
		teller := grc20reg.MustGet(c.TokenKey).RealmTeller(0, cur)
		if err := teller.Transfer(0, cur, redeemer, amounts[i]); err != nil {
			panic(ufmt.Sprintf("baskets: pay out %s: %s", shortToken(c.TokenKey), err.Error()))
		}
	}
}

// TransferShares moves the caller's basket shares to to.
func TransferShares(cur realm, basketID uint64, to address, amount int64) {
	b := mustGetBasket(basketID)
	caller := cur.Previous().Address()
	checkErr(b.shareLedger.ImpersonateTeller(caller).Transfer(0, cur, to, amount))
}

// ApproveShares grants spender an allowance of the caller's shares of the
// given basket (0 revokes).
func ApproveShares(cur realm, basketID uint64, spender address, amount int64) {
	b := mustGetBasket(basketID)
	caller := cur.Previous().Address()
	checkErr(b.shareLedger.ImpersonateTeller(caller).Approve(0, cur, spender, amount))
}

// TransferFromShares moves from's shares to to, spending the caller's
// allowance (the standard GRC20 pattern).
func TransferFromShares(cur realm, basketID uint64, from, to address, amount int64) {
	b := mustGetBasket(basketID)
	caller := cur.Previous().Address()
	checkErr(b.shareLedger.ImpersonateTeller(caller).TransferFrom(0, cur, from, to, amount))
}

// NumBaskets returns the number of baskets created so far.
func NumBaskets() int {
	return baskets.Size()
}

// BasketIDs returns all basket ids in creation order.
func BasketIDs() []uint64 {
	ids := make([]uint64, 0, baskets.Size())
	baskets.IterateByOffset(0, baskets.Size(), func(key string, value any) bool {
		ids = append(ids, value.(*basket).id)
		return false
	})
	return ids
}

// BasketName returns the basket's display name.
func BasketName(id uint64) string {
	return mustGetBasket(id).name
}

// BasketSymbol returns the basket's share token symbol.
func BasketSymbol(id uint64) string {
	return mustGetBasket(id).symbol
}

// BasketShareKey returns the grc20reg key of the basket's share token.
func BasketShareKey(id uint64) string {
	return fqname.Construct(realmPath, mustGetBasket(id).symbol)
}

// BasketConstituentKeys returns the grc20reg keys of the basket's
// constituents, in creation order.
func BasketConstituentKeys(id uint64) []string {
	b := mustGetBasket(id)
	keys := make([]string, len(b.constituents))
	for i, c := range b.constituents {
		keys[i] = c.TokenKey
	}
	return keys
}

// BasketUnits returns the raw units per whole share each constituent was
// created with, in creation order (the first-deposit price table).
func BasketUnits(id uint64) []int64 {
	b := mustGetBasket(id)
	units := make([]int64, len(b.constituents))
	for i, c := range b.constituents {
		units[i] = c.Units
	}
	return units
}

// BasketHoldings returns the tracked constituent holdings, in creation
// order; nil before the first deposit.
func BasketHoldings(id uint64) []int64 {
	b := mustGetBasket(id)
	if b.holdings == nil {
		return nil
	}
	out := make([]int64, len(b.holdings))
	copy(out, b.holdings)
	return out
}

// BasketSupply returns the share token's total supply.
func BasketSupply(id uint64) int64 {
	return mustGetBasket(id).shareToken.TotalSupply()
}

// ShareBalanceOf returns the raw share balance of owner.
func ShareBalanceOf(id uint64, owner address) int64 {
	return mustGetBasket(id).shareToken.BalanceOf(owner)
}

// ShareAllowance returns the remaining share allowance spender holds over
// owner's shares.
func ShareAllowance(id uint64, owner, spender address) int64 {
	return mustGetBasket(id).shareToken.Allowance(owner, spender)
}

// QuoteDeposit returns what a deposit of amount raw shares would pull of
// every constituent right now: the creation units table before the
// basket's first deposit, else the live pro-rata mix — the same numbers
// Deposit moves, from the same pricing core, with the same validations
// (minus the caller's balances and allowances). A pure view: nothing
// moves, nothing changes.
func QuoteDeposit(id uint64, amount int64) []int64 {
	b := mustGetBasket(id)
	if amount <= 0 {
		panic(basketmath.ErrInvalidShares.Error())
	}
	return depositAmountsFor(b, amount)
}

// QuoteRedeem returns what a redemption of shares raw share units would
// pay out of every constituent right now — the same numbers Redeem moves
// and the same validations (the minimum-supply floor included; the quote
// is against the whole supply, not any caller's balance). A pure view.
func QuoteRedeem(id uint64, shares int64) []int64 {
	b := mustGetBasket(id)
	supply := b.shareToken.TotalSupply()
	amounts, err := basketmath.RedeemAmounts(shares, supply, b.holdings)
	checkErr(err)
	checkErr(basketmath.CheckMinSupply(supply-shares, MinBasketSupply))
	return amounts
}

// BasketCreator returns the basket creator's address.
func BasketCreator(id uint64) address {
	return mustGetBasket(id).creator
}

// BasketDepositFeeBps returns the basket's deposit fee in basis points
// of the shares a deposit mints, paid to the creator.
func BasketDepositFeeBps(id uint64) int64 {
	return mustGetBasket(id).feeBps
}

// BasketDepositCount returns how many deposits the basket has taken.
func BasketDepositCount(id uint64) int64 {
	return mustGetBasket(id).deposits
}

// BasketSupplyHistory returns the supply-trend window: the total
// supply after each vault action, oldest first; it starts at 0 from
// creation and never holds more than maxSupplyHistory points.
func BasketSupplyHistory(id uint64) []int64 {
	b := mustGetBasket(id)
	out := make([]int64, len(b.history))
	copy(out, b.history)
	return out
}

// Render serves the realm's web pages: the home page lists the newest
// 20 baskets and the recent vault activity; "<id>" is one basket's page
// with its live holdings, its share token, ready-made links for the
// faucet, the vault approvals, deposit and redeem, the emitted events
// and the basket's activity. No state changes.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if id, err := strconv.ParseUint(path, 10, 64); err == nil && baskets.Get(paddedKey(id)) != nil {
		return renderBasket(id)
	}
	return renderNotFound(path)
}

// realmURL is this realm's page URL path, e.g. /r/gno.land/r/ns/baskets.
func realmURL() string {
	return strings.TrimPrefix(realmPath, runtime.ChainDomain())
}

// basketURL is one basket's page URL, e.g. .../baskets:3.
func basketURL(id uint64) string {
	return realmURL() + ":" + strconv.FormatUint(id, 10)
}

// actionURL is a pre-filled gnoweb call link to this realm's function
// fn, with the call's arguments as key/value pairs.
func actionURL(fn string, args ...string) string {
	return txlink.Realm(realmPath).Call(fn, args...)
}

// renderHome lists the newest baskets and the recent vault activity.
func renderHome() string {
	lines := []string{}
	add := func(s string) { lines = append(lines, s) }

	add("# baskets")
	add("")
	add("Oracle-free, in-kind index baskets of GRC20 tokens. Deposit the exact pro-rata mix and receive basket shares; burn shares and receive the mix back. Testnet demo, mock tokens only, not audited.")
	add("")

	table := mdtable.Table{Headers: []string{"Id", "Name", "Symbol", "Constituents (per whole share)", "Total shares"}}
	ids := BasketIDs()
	shown := ids
	if len(ids) > maxHomeBaskets {
		shown = ids[len(ids)-maxHomeBaskets:]
	}
	for _, id := range shown {
		b := mustGetBasket(id)
		mix := make([]string, len(b.constituents))
		for i, c := range b.constituents {
			mix[i] = shortToken(c.TokenKey) + ":" + fmtAmount(c.Units)
		}
		table.Append([]string{
			"[" + strconv.FormatUint(id, 10) + "](" + basketURL(id) + ")",
			sanitize.TableCell(b.name),
			b.symbol,
			strings.Join(mix, ", "),
			fmtAmount(b.shareToken.TotalSupply()),
		})
	}
	add(table.String())
	add("")
	if len(shown) < len(ids) {
		add(ufmt.Sprintf("Showing the newest %d of %d baskets.", len(shown), len(ids)))
		add("")
	}

	// Leaderboard: the baskets of the same newest-maxHomeBaskets window
	// the list above shows (ids is read once, at the top) that have
	// taken a deposit, ranked by deposits taken, then total shares,
	// then id — insertion sort, the list is short and this keeps the
	// realm free of a sort dependency. At most maxLeaderboardRows rows
	// are shown, so long-dead baskets outside the window can never sit
	// at the top and the page stays bounded.
	ranked := []*basket{}
	for _, id := range shown {
		b := mustGetBasket(id)
		if b.deposits > 0 {
			ranked = append(ranked, b)
		}
	}
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0; j-- {
			a, c := ranked[j-1], ranked[j]
			if !(a.deposits < c.deposits ||
				(a.deposits == c.deposits &&
					a.shareToken.TotalSupply() < c.shareToken.TotalSupply())) {
				break
			}
			ranked[j-1], ranked[j] = ranked[j], ranked[j-1]
		}
	}
	add("## Leaderboard")
	add("")
	add(ufmt.Sprintf("The newest %d baskets ranked by deposits taken (then total shares; share totals across baskets are not comparable — each basket has its own units table):", maxHomeBaskets))
	add("")
	if len(ranked) == 0 {
		add("No deposits yet — the first basket to take one tops this table.")
	} else {
		top := ranked
		if len(top) > maxLeaderboardRows {
			top = top[:maxLeaderboardRows]
		}
		lb := mdtable.Table{Headers: []string{"Basket", "Deposits", "Total shares", "Trend"}}
		for _, b := range top {
			lb.Append([]string{
				"[" + sanitize.TableCell(b.name) + " (" + b.symbol + ")](" + basketURL(b.id) + ")",
				strconv.FormatInt(b.deposits, 10),
				fmtAmount(b.shareToken.TotalSupply()),
				sparkline(b.history),
			})
		}
		add(lb.String())
		if len(top) < len(ranked) {
			add("")
			add(ufmt.Sprintf("Showing the top %d of %d ranked baskets.", len(top), len(ranked)))
		}
	}
	add("")

	add("## Recent activity")
	add("")
	add(activityTable(0, maxActivityRows))
	add("")

	add("## Use")
	add("")
	add("Create a basket (each constituent is tokenKey:units per whole share; no balances needed):")
	add("")
	add("    gnokey maketx call <key-name> --pkgpath " + realmPath +
		" --func CreateBasket --args \"Magnificent Seven\" --args M7" +
		" --args <tokenKey>:<units> ... --chainid <chain-id> --remote <rpc>" +
		" --gas-wanted 5000000 --gas-fee 1000000ugnot --broadcast")
	add("")
	add("Every basket page (" + realmURL() + ":<id>) carries ready-made links for the mxstocks faucet, the exact one-share vault approvals, Deposit, DepositBest (as many shares as your balances allow) and Redeem; a basket's creator may set a deposit fee paid in shares (SetDepositFee). Share tokens are ordinary GRC20 tokens. Rejections keep the vault exact: no zero-constituent moves, no share supply left between zero and one whole share.")
	return strings.Join(lines, "\n")
}

// renderBasket is one basket's page.
func renderBasket(id uint64) string {
	b := mustGetBasket(id)
	vault := chain.PackageAddress(realmPath).String()
	idStr := strconv.FormatUint(id, 10)

	lines := []string{}
	add := func(s string) { lines = append(lines, s) }

	add("# " + sanitize.InlineText(b.name) + " (" + b.symbol + ")")
	add("")
	add(ufmt.Sprintf(
		"Basket %s; share token `%s` (%d decimals); total shares %s. The share token is an ordinary GRC20 token in the registry.",
		idStr, BasketShareKey(id), ShareDecimals, fmtAmount(b.shareToken.TotalSupply())))
	if b.feeBps > 0 {
		add(ufmt.Sprintf(
			"Deposit fee %s of the shares a deposit mints goes to the creator; the tracked mix and the oracle-free pricing are never touched.",
			fmtBps(b.feeBps)))
	}
	add("")

	add("## Holdings")
	add("")
	holdTable := mdtable.Table{Headers: []string{"Constituent", "Per whole share", "Tracked holdings", "1-share deposit costs now"}}
	for i, c := range b.constituents {
		holdings := fmtAmount(0)
		if b.holdings != nil {
			holdings = fmtAmount(b.holdings[i])
		}
		costCell := "?"
		if cost := oneShareCost(b, i); cost >= 0 {
			costCell = fmtAmount(cost)
		}
		holdTable.Append([]string{
			shortToken(c.TokenKey),
			fmtAmount(c.Units),
			holdings,
			costCell,
		})
	}
	add(holdTable.String())
	add("")

	if len(b.history) >= 2 {
		add("## Trend")
		add("")
		add(ufmt.Sprintf(
			"Total shares after each vault action (last %d): %s (%s → %s)",
			len(b.history), sparkline(b.history),
			fmtAmount(b.history[0]), fmtAmount(b.history[len(b.history)-1])))
		add("")
	}

	add("## Actions (one whole share)")
	add("")
	add("Ready-made links pre-fill a gnoweb transaction form (each needs a connected wallet with gas):")
	add("")
	for i, c := range b.constituents {
		sym := shortToken(c.TokenKey)
		pkg, _ := fqname.Parse(c.TokenKey)
		line := "- **" + sym + "**: [faucet](" +
			txlink.Realm(pkg).Call("Faucet", "symbol", sym) + ")"
		if cost := oneShareCost(b, i); cost >= 0 {
			line += ufmt.Sprintf(
				", [approve %s to the vault](%s)",
				fmtAmount(cost),
				txlink.Realm(pkg).Call("Approve",
					"symbol", sym,
					"spender", vault,
					"amount", strconv.FormatInt(cost, 10)))
		}
		add(line)
	}
	add("- [Deposit 1.000000 shares](" + actionURL("Deposit", "basketID", idStr, "amount", "1000000",
		"maxFeeBps", strconv.FormatInt(b.feeBps, 10)) + ") — maxFeeBps pre-filled with the current fee")
	add("- [Deposit best](" + actionURL("DepositBest", "basketID", idStr,
		"maxFeeBps", strconv.FormatInt(b.feeBps, 10)) + ") — as many shares as your balances allow")
	add("- [Redeem 1.000000 shares](" + actionURL("Redeem", "basketID", idStr, "shares", "1000000") + ")")
	add("- [Transfer shares](" + actionURL("TransferShares", "basketID", idStr, "to", "", "amount", "") + ")")
	add("- [Approve shares](" + actionURL("ApproveShares", "basketID", idStr, "spender", "", "amount", "") + ")")
	add("- [Set deposit fee](" + actionURL("SetDepositFee", "basketID", idStr, "bps", "") + ") — creator only, in bps")
	add("")

	add("## Events")
	add("")
	evTable := mdtable.Table{Headers: []string{"Event", "Attributes"}}
	evTable.Append([]string{"CreateBasket", "id, symbol, name, creator, constituents"})
	evTable.Append([]string{"Deposit", "basket, depositor, shares, feeShares"})
	evTable.Append([]string{"Redeem", "basket, redeemer, shares"})
	evTable.Append([]string{"SetDepositFee", "basket, bps"})
	add(evTable.String())
	add("")

	add("## Activity")
	add("")
	add(activityTable(id, maxActivityRows))
	add("")
	add("[All baskets](" + realmURL() + ")")
	return strings.Join(lines, "\n")
}

// renderNotFound is the fallback page for unknown routes.
func renderNotFound(path string) string {
	return "# baskets\n\npage not found: " + sanitize.InlineText(path) +
		"\n\n[All baskets](" + realmURL() + ")\n"
}

// activityTable renders up to rows recent activity entries, newest
// first; basketID 0 means every basket.
func activityTable(basketID uint64, rows int) string {
	table := mdtable.Table{Headers: []string{"Action", "Basket", "Actor", "Shares"}}
	n := 0
	for i := len(activity) - 1; i >= 0 && n < rows; i-- {
		e := activity[i]
		if basketID != 0 && e.BasketID != basketID {
			continue
		}
		table.Append([]string{
			e.Kind,
			"[" + strconv.FormatUint(e.BasketID, 10) + "](" + basketURL(e.BasketID) + ")",
			e.Actor.String(),
			fmtAmount(e.Shares),
		})
		n++
	}
	return table.String()
}

// oneShareCost returns what depositing exactly one whole share pulls of
// constituent i right now: the creation units table before the first
// deposit, else ceil(holdings*shareScale/supply) of the live mix. -1 if
// the product overflows int64.
func oneShareCost(b *basket, i int) int64 {
	supply := b.shareToken.TotalSupply()
	if supply == 0 {
		return b.constituents[i].Units
	}
	amt, err := basketmath.MulDivCeil(shareScale, b.holdings[i], supply)
	if err != nil {
		return -1
	}
	return amt
}

// recordSupply appends the current total supply to the trend window,
// dropping the oldest points beyond maxSupplyHistory.
func (b *basket) recordSupply() {
	b.history = append(b.history, b.shareToken.TotalSupply())
	if len(b.history) > maxSupplyHistory {
		b.history = b.history[len(b.history)-maxSupplyHistory:]
	}
}

// sparkBars are the trend characters, low to high; the bars are unicode
// block elements so gnoweb needs no scripts to show a trend.
const sparkBars = "▁▂▃▄▅▆▇█"

// sparkline renders the supply-trend window as one bar per point,
// scaled to the window's own minimum and maximum. A flat window (and a
// single point) renders the middle bar, so a young basket shows life
// without lying about direction.
func sparkline(history []int64) string {
	if len(history) == 0 {
		return ""
	}
	bars := []rune(sparkBars)
	min, max := history[0], history[0]
	for _, v := range history[1:] {
		if v < min {
			min = v
		}
		if v > max {
			max = v
		}
	}
	out := make([]rune, len(history))
	for i, v := range history {
		if max == min {
			out[i] = bars[len(bars)/2]
			continue
		}
		idx, err := basketmath.MulDivFloor(v-min, int64(len(bars)-1), max-min)
		if err != nil {
			out[i] = bars[0]
			continue
		}
		out[i] = bars[idx]
	}
	return string(out)
}

// fmtBps renders a basis-point fee as a percentage, 250 -> "2.50%".
// The two decimals are padded by hand: ufmt's width/zero flags are not
// relied on.
func fmtBps(bps int64) string {
	frac := strconv.Itoa(int(bps % 100))
	if len(frac) < 2 {
		frac = "0" + frac
	}
	return strconv.Itoa(int(bps/100)) + "." + frac + "%"
}

// parseConstituent parses a "tokenKey:units" string. The separator is
// unambiguous: registry keys never contain ':'.
func parseConstituent(s string) Constituent {
	parts := strings.Split(s, ":")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		panic("baskets: invalid constituent " + s + " (want tokenKey:units)")
	}
	units, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || units <= 0 {
		panic("baskets: invalid constituent units in " + s + " (want units > 0)")
	}
	return Constituent{TokenKey: parts[0], Units: units}
}

// mustGetBasket resolves a basket by id, panicking on anything that was
// never created.
func mustGetBasket(id uint64) *basket {
	v := baskets.Get(paddedKey(id))
	if v == nil {
		panic("baskets: unknown basket: " + strconv.FormatUint(id, 10))
	}
	return v.(*basket)
}

// checkErr turns basketmath and grc20 errors into panics at the realm
// boundary. The errors' own messages (already prefixed by their packages)
// are kept verbatim so callers see the exact rule that fired.
func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// paddedKey is id's zero-padded decimal, so avl order equals numeric
// order.
func paddedKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// shortToken returns a registry key's symbol part for display.
func shortToken(tokenKey string) string {
	_, name := fqname.Parse(tokenKey)
	return name
}

// fmtAmount renders a raw 6-decimal amount as a whole.fraction string
// (1500002 -> "1.500002"). raw must be non-negative.
func fmtAmount(raw int64) string {
	whole := raw / shareScale
	frac := raw % shareScale
	s := strconv.FormatInt(frac, 10)
	for len(s) < ShareDecimals {
		s = "0" + s
	}
	return strconv.FormatInt(whole, 10) + "." + s
}
