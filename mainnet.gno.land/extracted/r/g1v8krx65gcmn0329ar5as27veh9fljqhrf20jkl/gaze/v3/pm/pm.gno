// Package pm is the pure parimutuel market of Gaze.
//
// It ports PM.sol. Every market holds a pot of collateral, YES and NO shares are
// bought at par and the holders of the winning side split the whole pot pro
// rata. When one side has no supply at resolution the market refunds at par, and
// a resolver may take a fee of at most ten percent of the pot.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package pm

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/ledger"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// Denom is the single collateral denom of the parimutuel book.
const Denom = "ugnot"

// MaxResolverFeeBps is the ceiling a resolver may charge.
const MaxResolverFeeBps int64 = 1000

// Market is one parimutuel market. Creator is the account that opened it and
// has no right over it: only the resolver closes and resolves the market.
type Market struct {
	Id             string
	NoId           string
	Creator        address
	Description    string
	Resolver       address
	Close          int64
	CanClose       bool
	Resolved       bool
	Outcome        bool
	Pot            *uint256.Uint
	PayoutPerShare *uint256.Uint
}

var (
	markets      *avl.Tree
	marketIndex  *avl.Tree
	marketCount  int
	resolverFees *avl.Tree
	userMarkets  *avl.Tree
)

func init() {
	markets = avl.NewTree()
	marketIndex = avl.NewTree()
	resolverFees = avl.NewTree()
	userMarkets = avl.NewTree()
}

func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

func callerAddr() address {
	return unsafe.PreviousRealm().Address()
}

func nowUnix() int64 {
	return time.Now().Unix()
}

// Q is the fixed point scale of the payout per share.
func Q() *uint256.Uint {
	return math.Q()
}

// GetMarketId derives the YES share id of the market that creator opens with a
// description and resolver. The hash covers the package path of this realm and
// each field with its length, so no other pm market, and no market of another
// realm that mints into the share ledger, has the same id. Two creators that
// open markets with the same fields get two markets, and one creator gets one.
func GetMarketId(creator address, description string, resolver address) string {
	return ledger.DeriveId(shares.PmPath, "YES", creator.String(), description, resolver.String())
}

// GetNoId derives the NO share id from the YES id.
func GetNoId(marketId string) string {
	return ledger.DeriveId(shares.PmPath, "NO", marketId)
}

// GetMarket returns a copy of a market or panics. The copy shares no pointer with
// the stored record, so a caller in another realm cannot write the market through
// it.
func GetMarket(marketId string) Market {
	m := *getMarket(marketId)
	m.Pot = m.Pot.Clone()
	m.PayoutPerShare = m.PayoutPerShare.Clone()
	return m
}

// getMarket returns the stored market or panics.
func getMarket(marketId string) *Market {
	v := markets.Get(marketId)
	if v == nil {
		errors.Fail(errors.NotFound, "market not found")
	}
	return v.(*Market)
}

// CreateMarket opens a parimutuel market whose creator is the caller. The
// resolver must be a canonical address (errors.RequireAddress): a MsgCall
// passes an address argument as a string that nothing checks, and no account
// could resolve a market for any other string.
func CreateMarket(cur realm, description string, resolver address, close int64, canClose bool) (string, string) {
	if close <= nowUnix() {
		errors.Fail(errors.Validation, "invalid close time")
	}
	errors.RequireAddress("resolver", resolver)
	creator := cur.Previous().Address()
	marketId := GetMarketId(creator, description, resolver)
	if markets.Has(marketId) {
		errors.Fail(errors.State, "market exists")
	}
	noId := GetNoId(marketId)
	m := &Market{
		Id:             marketId,
		NoId:           noId,
		Creator:        creator,
		Description:    description,
		Resolver:       resolver,
		Close:          close,
		CanClose:       canClose,
		Resolved:       false,
		Outcome:        false,
		Pot:            uint256.Zero(),
		PayoutPerShare: uint256.Zero(),
	}
	markets.Set(marketId, m)
	marketIndex.Set(indexKey(marketCount), marketId)
	marketCount++
	chain.Emit("Created", "marketId", marketId, "noId", noId, "creator", creator.String(),
		"resolver", resolver.String())
	return marketId, noId
}

func indexKey(i int) string {
	out := strconv.Itoa(i)
	for len(out) < 10 {
		out = "0" + out
	}
	return out
}

// CloseMarket lets a resolver end trading early.
func CloseMarket(cur realm, marketId string) {
	m := getMarket(marketId)
	if callerAddr() != m.Resolver {
		errors.Fail(errors.Unauthorized, "only the resolver may close")
	}
	if !m.CanClose {
		errors.Fail(errors.State, "market is not closable")
	}
	if m.Resolved {
		errors.Fail(errors.State, "market resolved")
	}
	if nowUnix() >= m.Close {
		errors.Fail(errors.State, "market already closed")
	}
	m.Close = nowUnix()
	chain.Emit("Closed", "marketId", marketId, "closedAt", math.FormatI64(m.Close))
}

// TradingOpen reports whether positions may be opened.
func TradingOpen(marketId string) bool {
	m := getMarket(marketId)
	return !m.Resolved && nowUnix() < m.Close
}

// selfCoin returns the realm balance of the collateral denom.
func selfCoin(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
}

// LockedTotal returns the pot the realm owes across unresolved markets.
func LockedTotal() *uint256.Uint {
	total := uint256.Zero()
	markets.Iterate("", "", func(key string, value any) bool {
		m := value.(*Market)
		if !m.Resolved {
			total = math.Add(total, m.Pot)
		}
		return false
	})
	return total
}

func sendCoins(cur realm, to address, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	if selfCoin(cur) < n {
		errors.Fail(errors.Transfer, "realm balance below payout")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), to,
		chain.NewCoins(chain.NewCoin(Denom, n)))
}

// owedTotal returns the pots of every market: the pots of unresolved markets
// and what resolved markets still owe the holders who have not claimed.
func owedTotal() *uint256.Uint {
	total := uint256.Zero()
	markets.Iterate("", "", func(key string, value any) bool {
		total = math.Add(total, value.(*Market).Pot)
		return false
	})
	return total
}

// requireBacked checks that the realm holds every pot plus the new amount.
func requireBacked(cur realm, extra *uint256.Uint) {
	required := math.Add(owedTotal(), extra)
	if uint256.NewUint(uint64(selfCoin(cur))).Lt(required) {
		errors.Fail(errors.State, "collateral not sent with the call")
	}
}

// requirePayment checks that the caller paid the amount a buy adds to a pot.
// Only a direct user call can pay: in a MsgCall the chain credits the sent
// coins to this realm before execution. A MsgRun script also reports its coins
// in OriginSend, but they stay with the script's caller, so IsUserCall is
// required rather than IsUser. The coins must be exactly the amount, in this
// denom only, so nothing is left here outside a pot.
//
// The entry point also calls runtime.AssertOriginCall in its own body, because
// that assertion counts call frames and fails from inside a helper. It runs at
// the end of the body: a message is atomic, so its failure reverts the call.
func requirePayment(cur realm, amount *uint256.Uint) {
	if !cur.Previous().IsUserCall() {
		errors.Fail(errors.Unauthorized, "collateral can only be paid by a direct user call")
	}
	sent := uint256.Zero()
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != Denom {
			errors.Fail(errors.Transfer, "the call sent a coin other than the collateral")
		}
		sent = math.Add(sent, uint256.NewUint(uint64(coin.Amount)))
	}
	if !sent.Eq(amount) {
		errors.Fail(errors.Transfer, "the call must send exactly the collateral it spends")
	}
}

func requireOpen(m *Market) {
	if m.Resolved {
		errors.Fail(errors.State, "market resolved")
	}
	if nowUnix() >= m.Close {
		errors.Fail(errors.State, "market closed")
	}
}

// BuyYes buys YES shares at par with the collateral sent with the call.
func BuyYes(cur realm, marketId string, collateral int64, to address) *uint256.Uint {
	amount := math.Amount("amount", collateral)
	errors.RequireAddress("receiver", to)
	m := getMarket(marketId)
	requireOpen(m)
	if amount.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	requirePayment(cur, amount)
	requireBacked(cur, amount)
	shares.Mint(cross(cur), to, m.Id, amount)
	m.Pot = math.Add(m.Pot, amount)
	recordUser(to, m.Id)
	chain.Emit("Bought", "to", to.String(), "id", m.Id, "amount", amount.String())
	runtime.AssertOriginCall()
	return amount.Clone()
}

// BuyNo buys NO shares at par.
func BuyNo(cur realm, marketId string, collateral int64, to address) *uint256.Uint {
	amount := math.Amount("amount", collateral)
	errors.RequireAddress("receiver", to)
	m := getMarket(marketId)
	requireOpen(m)
	if amount.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	requirePayment(cur, amount)
	requireBacked(cur, amount)
	shares.Mint(cross(cur), to, m.NoId, amount)
	m.Pot = math.Add(m.Pot, amount)
	recordUser(to, m.Id)
	chain.Emit("Bought", "to", to.String(), "id", m.NoId, "amount", amount.String())
	runtime.AssertOriginCall()
	return amount.Clone()
}

// SellYes returns YES shares to the pot for par collateral.
func SellYes(cur realm, marketId string, amount int64, to address) {
	sell(cur, marketId, true, math.Amount("amount", amount), to)
}

// SellNo returns NO shares to the pot for par collateral.
func SellNo(cur realm, marketId string, amount int64, to address) {
	sell(cur, marketId, false, math.Amount("amount", amount), to)
}

func sell(cur realm, marketId string, yes bool, amount *uint256.Uint, to address) {
	if amount.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	errors.RequireAddress("receiver", to)
	m := getMarket(marketId)
	requireOpen(m)
	id := m.NoId
	if yes {
		id = m.Id
	}
	shares.Burn(cross(cur), callerAddr(), id, amount)
	m.Pot = math.Sub(m.Pot, amount)
	sendCoins(cur, to, amount)
	chain.Emit("Sold", "to", to.String(), "id", id, "amount", amount.String())
}

// SetResolverFeeBps lets a caller set the fee it charges as a resolver.
func SetResolverFeeBps(cur realm, bps int64) {
	if bps < 0 || bps > MaxResolverFeeBps {
		errors.Fail(errors.State, "resolver fee above 10 percent")
	}
	resolverFees.Set(callerAddr().String(), bps)
	chain.Emit("ResolverFeeSet", "resolver", callerAddr().String(), "bps", math.FormatI64(bps))
}

// ResolverFeeBps returns the fee a resolver charges.
func ResolverFeeBps(resolver address) int64 {
	v := resolverFees.Get(resolver.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Resolve sets the winning side and prices the winning share.
func Resolve(cur realm, marketId string, outcome bool) {
	m := getMarket(marketId)
	if callerAddr() != m.Resolver {
		errors.Fail(errors.Unauthorized, "only the resolver may resolve")
	}
	if m.Resolved {
		errors.Fail(errors.State, "already resolved")
	}
	if nowUnix() < m.Close {
		errors.Fail(errors.State, "market not closed")
	}
	yesSupply := shares.TotalSupply(m.Id)
	noSupply := shares.TotalSupply(m.NoId)

	// One sided markets refund at par, so the payout per share stays zero and
	// claim falls back to a one to one refund.
	if yesSupply.IsZero() || noSupply.IsZero() {
		m.PayoutPerShare = uint256.Zero()
		m.Resolved = true
		m.Outcome = false
		chain.Emit("Resolved", "marketId", marketId, "outcome", "false")
		return
	}

	bps := ResolverFeeBps(m.Resolver)
	if bps != 0 {
		fee := math.MulBps(m.Pot, math.I64(bps))
		if !fee.IsZero() {
			m.Pot = math.Sub(m.Pot, fee)
			sendCoins(cur, m.Resolver, fee)
		}
	}

	winningSupply := noSupply
	if outcome {
		winningSupply = yesSupply
	}
	m.PayoutPerShare = math.MulDiv(m.Pot, Q(), winningSupply)
	m.Resolved = true
	m.Outcome = outcome
	chain.Emit("Resolved", "marketId", marketId, "outcome", boolString(outcome))
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// Claim pays the caller winning shares. When the market refunded at par the
// caller is paid for whichever side it holds.
func Claim(cur realm, marketId string, to address) (*uint256.Uint, *uint256.Uint) {
	errors.RequireAddress("receiver", to)
	m := getMarket(marketId)
	if !m.Resolved {
		errors.Fail(errors.State, "market not resolved")
	}
	caller := callerAddr()
	winId := m.NoId
	if m.Outcome {
		winId = m.Id
	}
	userShares := shares.BalanceOf(caller, winId)

	if userShares.IsZero() && m.PayoutPerShare.IsZero() {
		other := m.Id
		if winId == m.Id {
			other = m.NoId
		}
		userShares = shares.BalanceOf(caller, other)
		if userShares.IsZero() {
			errors.Fail(errors.State, "no winning shares")
		}
		winId = other
	} else if userShares.IsZero() {
		errors.Fail(errors.State, "no winning shares")
	}

	payout := userShares.Clone()
	if !m.PayoutPerShare.IsZero() {
		payout = math.MulDiv(userShares, m.PayoutPerShare, Q())
	}
	shares.Burn(cross(cur), caller, winId, userShares)
	m.Pot = math.Sub(m.Pot, payout)
	sendCoins(cur, to, payout)
	chain.Emit("Claimed", "to", to.String(), "id", winId,
		"shares", userShares.String(), "payout", payout.String())
	return userShares, payout
}

func recordUser(user address, marketId string) {
	if userMarkets == nil {
		userMarkets = avl.NewTree()
	}
	userMarkets.Set(user.String()+"/"+marketId, true)
}

// MarketCount returns the number of markets.
func MarketCount() int {
	return marketCount
}

// MarketAt returns the market id at an index.
func MarketAt(i int) (string, bool) {
	v := marketIndex.Get(indexKey(i))
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// WinningId returns the winning share id.
func WinningId(marketId string) string {
	m := getMarket(marketId)
	if m.Outcome {
		return m.Id
	}
	return m.NoId
}

// ImpliedYesOdds returns the gross YES pool weighting in basis points.
// Parimutuel weights remain provisional until the market closes; this is not
// an AMM execution-price quote.
func ImpliedYesOdds(marketId string) int64 {
	m := getMarket(marketId)
	total := math.Add(shares.TotalSupply(m.Id), shares.TotalSupply(m.NoId))
	if total.IsZero() {
		return 5000
	}
	return math.ToInt64(math.MulDiv(shares.TotalSupply(m.Id), math.I64(math.BPS), total))
}

// MarketInfo is a view of one market.
type MarketInfo struct {
	Id             string
	NoId           string
	Creator        address
	Description    string
	Resolver       address
	Close          int64
	CanClose       bool
	Resolved       bool
	Outcome        bool
	Pot            *uint256.Uint
	PayoutPerShare *uint256.Uint
	YesSupply      *uint256.Uint
	NoSupply       *uint256.Uint
}

// Info returns a view of one market.
func Info(marketId string) MarketInfo {
	m := getMarket(marketId)
	return MarketInfo{
		Id:             m.Id,
		NoId:           m.NoId,
		Creator:        m.Creator,
		Description:    m.Description,
		Resolver:       m.Resolver,
		Close:          m.Close,
		CanClose:       m.CanClose,
		Resolved:       m.Resolved,
		Outcome:        m.Outcome,
		Pot:            m.Pot.Clone(),
		PayoutPerShare: m.PayoutPerShare.Clone(),
		YesSupply:      shares.TotalSupply(m.Id),
		NoSupply:       shares.TotalSupply(m.NoId),
	}
}

// Render shows the parimutuel book.
func Render(path string) string {
	var b strings.Builder
	if path == "" {
		b.WriteString("# Gaze parimutuel markets\n\n")
		b.WriteString("markets: " + strconv.Itoa(marketCount) + "\n\n")
		for i := 0; i < marketCount; i++ {
			id, _ := MarketAt(i)
			m := getMarket(id)
			status := "open"
			if m.Resolved {
				status = "resolved " + boolString(m.Outcome)
			}
			b.WriteString("- " + m.Description + "\n")
			b.WriteString("  id: " + id + "\n")
			b.WriteString("  status: " + status + "\n")
			b.WriteString("  pot: " + m.Pot.String() + "\n")
			b.WriteString("  yes supply: " + shares.TotalSupply(m.Id).String() + "\n")
			b.WriteString("  no supply: " + shares.TotalSupply(m.NoId).String() + "\n")
		}
		return b.String()
	}
	m := getMarket(path)
	b.WriteString("# " + m.Description + "\n\n")
	b.WriteString("- id: " + m.Id + "\n")
	b.WriteString("- no id: " + m.NoId + "\n")
	b.WriteString("- creator: " + m.Creator.String() + "\n")
	b.WriteString("- resolver: " + m.Resolver.String() + "\n")
	b.WriteString("- close: " + strconv.FormatInt(m.Close, 10) + "\n")
	b.WriteString("- resolved: " + boolString(m.Resolved) + "\n")
	b.WriteString("- pot: " + m.Pot.String() + "\n")
	b.WriteString("- payout per share: " + m.PayoutPerShare.String() + "\n")
	return b.String()
}

// MarketView is a copy of a market record for callers outside the realm.
type MarketView struct {
	Id             string
	NoId           string
	Creator        address
	Description    string
	Resolver       address
	Close          int64
	Resolved       bool
	Outcome        bool
	Pot            *uint256.Uint
	PayoutPerShare *uint256.Uint
	YesSupply      *uint256.Uint
	NoSupply       *uint256.Uint
}

// GetMarkets returns a page of markets with their full state.
func GetMarkets(start, count int) []MarketView {
	if count <= 0 {
		count = 50
	}
	out := []MarketView{}
	for i := start; i < marketCount && len(out) < count; i++ {
		id, ok := MarketAt(i)
		if !ok {
			continue
		}
		out = append(out, marketViewOf(id))
	}
	return out
}

// GetUserMarkets returns a page of the markets in which a holder has a position.
func GetUserMarkets(user address, start, count int) []MarketView {
	if count <= 0 {
		count = 50
	}
	out := []MarketView{}
	if userMarkets == nil {
		return out
	}
	prefix := user.String() + "/"
	i := 0
	userMarkets.Iterate(prefix, prefix+"\xff", func(key string, value any) bool {
		if i < start {
			i++
			return false
		}
		marketId := key[len(prefix):]
		if markets.Has(marketId) {
			out = append(out, marketViewOf(marketId))
		}
		i++
		return len(out) >= count
	})
	return out
}

func marketViewOf(marketId string) MarketView {
	m := getMarket(marketId)
	return MarketView{
		Id:             m.Id,
		NoId:           m.NoId,
		Creator:        m.Creator,
		Description:    m.Description,
		Resolver:       m.Resolver,
		Close:          m.Close,
		Resolved:       m.Resolved,
		Outcome:        m.Outcome,
		Pot:            m.Pot.Clone(),
		PayoutPerShare: m.PayoutPerShare.Clone(),
		YesSupply:      shares.TotalSupply(m.Id),
		NoSupply:       shares.TotalSupply(m.NoId),
	}
}
