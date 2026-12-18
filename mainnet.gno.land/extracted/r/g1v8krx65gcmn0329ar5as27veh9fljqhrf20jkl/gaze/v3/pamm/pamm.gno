// Package pamm is the collateralized prediction market realm of Gaze.
//
// It ports PAMM.sol. Every market locks a single collateral denom, mints one
// YES share and one NO share per unit of collateral, and lets holders merge the
// pair back into collateral or claim the winning side after resolution. Shares
// live in the share ledger realm and pools live in the AMM realm, so this realm
// owns collateral custody and market lifecycle only.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package pamm

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/feehook"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/ledger"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// CollateralUgnot is the native Gno denom.
const CollateralUgnot = "ugnot"

// MaxResolverFeeBps is the ceiling a resolver may charge.
const MaxResolverFeeBps int64 = 1000

// MaxFeeTiers caps the fee tiers, and so the pools, of one market. Resolve and
// CloseMarket update the pool of every tier in one message, and so does a fee
// policy change, so the cap bounds the gas of those calls.
const MaxFeeTiers = 8

// Market is one YES/NO market. Creator is the account that opened it and has no
// right over it: only the resolver closes and resolves the market.
type Market struct {
	Id               string
	NoId             string
	Creator          address
	Description      string
	Resolver         address
	Collateral       string
	Close            int64
	CanClose         bool
	Resolved         bool
	Outcome          bool
	CollateralLocked *uint256.Uint
}

var (
	reserves     *avl.Tree // denom -> int64 collateral held by the realm
	markets      *avl.Tree // marketId -> *Market
	marketIndex  *avl.Tree // index -> marketId
	marketCount  int
	resolverFees *avl.Tree // resolver address -> int64 bps
	owners       *avl.Tree // marketId -> index of user markets? bounded per user below
	userMarkets  *avl.Tree // "user/marketId" -> true
)

func init() {
	reserves = avl.NewTree()
	markets = avl.NewTree()
	marketIndex = avl.NewTree()
	resolverFees = avl.NewTree()
	feeConfigs = avl.NewTree()
	ownerMarketsInit()
}

func ownerMarketsInit() {
	userMarkets = avl.NewTree()
}

// thisAddr returns the realm address, which holds collateral custody.
func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

// callerAddr returns the address that invoked the current realm entry point.
func callerAddr() address {
	return unsafe.PreviousRealm().Address()
}

func nowUnix() int64 {
	return time.Now().Unix()
}

// GetMarketId derives the YES share id of the market that creator opens with a
// description, resolver, and collateral. The Solidity helper hashes the last
// three fields packed back to back. Here the hash also covers the package path
// of this realm and the creator, and each field carries its length, so no other
// pamm market, and no market of another realm that mints into the share ledger,
// has the same id. Two creators that open markets with the same fields get two
// markets, and one creator gets one.
func GetMarketId(creator address, description string, resolver address, collateral string) string {
	return ledger.DeriveId(shares.PammPath, "YES", creator.String(), description, resolver.String(), collateral)
}

// GetNoId derives the NO share id from the YES id.
func GetNoId(marketId string) string {
	return ledger.DeriveId(shares.PammPath, "NO", marketId)
}

// GetMarket returns a copy of the market record or panics. With the stored
// record, a caller in another realm could write to this realm's storage
// through the CollateralLocked pointer.
func GetMarket(marketId string) *Market {
	m := *getMarket(marketId)
	m.CollateralLocked = m.CollateralLocked.Clone()
	return &m
}

// getMarket returns the stored market record or panics.
func getMarket(marketId string) *Market {
	v := markets.Get(marketId)
	if v == nil {
		errors.Fail(errors.NotFound, "market not found")
	}
	return v.(*Market)
}

// MarketById reports whether a market exists.
func MarketById(marketId string) bool {
	return markets.Has(marketId)
}

// TradingOpen reports whether new positions may be opened.
func TradingOpen(marketId string) bool {
	m := getMarket(marketId)
	return !m.Resolved && nowUnix() < m.Close
}

// ResolverFeeBps returns the fee a resolver charges.
func ResolverFeeBps(resolver address) int64 {
	v := resolverFees.Get(resolver.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// SetResolverFeeBps lets a caller set the fee it charges as a resolver.
func SetResolverFeeBps(cur realm, bps int64) {
	if bps < 0 || bps > MaxResolverFeeBps {
		errors.Fail(errors.State, "resolver fee above 10 percent")
	}
	caller := callerAddr()
	resolverFees.Set(caller.String(), bps)
	chain.Emit("ResolverFeeSet", "resolver", caller.String(), "bps", math.FormatI64(bps))
}

// CreateMarket opens a market whose creator is the caller. A call from another
// entry point of this realm keeps the caller of that entry point. Any caller may
// create one for itself as the resolver. The resolver must be a canonical
// address (errors.RequireAddress): a MsgCall passes an address argument as a
// string that nothing checks, and no account could resolve a market for any
// other string.
func CreateMarket(
	cur realm, description string, resolver address, collateral string, close int64, canClose bool,
) (string, string) {
	return createMarket(cur, cur.Previous().Address(), description, resolver, collateral, close, canClose)
}

// CreateMarketFor opens a market whose creator is the account that called a
// market factory: the router, gaspm or the resolver. The factory passes its own
// caller, and the market is the one that account would have opened with
// CreateMarket. Every other caller aborts, and the creator must be a canonical
// address.
func CreateMarketFor(
	cur realm, creator address, description string, resolver address, collateral string, close int64,
	canClose bool,
) (string, string) {
	if !isMarketFactory(cur.Previous().PkgPath()) {
		errors.Fail(errors.Unauthorized, "caller is not a market factory")
	}
	errors.RequireAddress("creator", creator)
	return createMarket(cur, creator, description, resolver, collateral, close, canClose)
}

// createMarket opens a market for creator.
func createMarket(
	cur realm, creator address, description string, resolver address, collateral string, close int64,
	canClose bool,
) (string, string) {
	errors.RequireAddress("resolver", resolver)
	if close <= nowUnix() {
		errors.Fail(errors.Validation, "invalid close time")
	}
	if collateral == "" {
		errors.Fail(errors.Validation, "invalid collateral")
	}
	marketId := GetMarketId(creator, description, resolver, collateral)
	if markets.Has(marketId) {
		errors.Fail(errors.State, "market exists")
	}
	noId := GetNoId(marketId)
	m := &Market{
		Id:               marketId,
		NoId:             noId,
		Creator:          creator,
		Description:      description,
		Resolver:         resolver,
		Collateral:       collateral,
		Close:            close,
		CanClose:         canClose,
		Resolved:         false,
		Outcome:          false,
		CollateralLocked: uint256.Zero(),
	}
	markets.Set(marketId, m)
	marketIndex.Set(indexKey(marketCount), marketId)
	marketCount++
	bindShareIds(cur, marketId, noId)
	chain.Emit("Created", "marketId", marketId, "noId", noId, "creator", creator.String(),
		"resolver", resolver.String(), "collateral", collateral, "close", math.FormatI64(close))
	return marketId, noId
}

// bindShareIds records the market identity on any pool created for the market.
// Pools are opened lazily, so nothing to do here beyond returning; the helper
// exists so the creation path reads like the Solidity event flow.
func bindShareIds(cur realm, marketId, noId string) {}

func indexKey(i int) string {
	padded := strconv.Itoa(i)
	for len(padded) < 10 {
		padded = "0" + padded
	}
	return padded
}

// CloseMarket lets a resolver end trading early.
func CloseMarket(cur realm, marketId string) {
	m := getMarket(marketId)
	caller := callerAddr()
	if caller != m.Resolver {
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
	syncPools(cur, m)
	chain.Emit("Closed", "marketId", marketId, "closedAt", math.FormatI64(m.Close), "by", caller.String())
}

// Resolve sets the winning outcome.
func Resolve(cur realm, marketId string, outcome bool) {
	m := getMarket(marketId)
	caller := callerAddr()
	if caller != m.Resolver {
		errors.Fail(errors.Unauthorized, "only the resolver may resolve")
	}
	if m.Resolved {
		errors.Fail(errors.State, "already resolved")
	}
	if nowUnix() < m.Close {
		errors.Fail(errors.State, "market not closed")
	}
	m.Resolved = true
	m.Outcome = outcome
	syncPools(cur, m)
	chain.Emit("Resolved", "marketId", marketId, "outcome", boolString(outcome))
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// syncPools pushes lifecycle data to every pool of the market. Pools are keyed
// by (yesId, noId, feeId), and the market stores its canonical pool fees in a
// small registry.
var marketFees *avl.Tree // marketId -> comma separated fee ids

func feeList(marketId string) []string {
	if marketFees == nil {
		marketFees = avl.NewTree()
	}
	v := marketFees.Get(marketId)
	if v == nil {
		return nil
	}
	return strings.Split(v.(string), ",")
}

// RegisterFeeId records a pool fee tier used by a market so lifecycle changes
// reach every pool. Only a deployment realm may call it. The entry points of
// this realm register the tier of the pool they use through ensurePool when a
// deployment realm calls them, and CreateMarketAndSeed registers the tier it
// seeds.
func RegisterFeeId(cur realm, marketId, feeId string) {
	requireDeploymentRealm(cur)
	getMarket(marketId)
	registerFeeId(marketId, feeId)
}

// registerFeeId adds a fee tier to a market. The registry stores the tiers as one
// comma separated string, so a fee id must be non empty and free of commas, and a
// market keeps at most MaxFeeTiers tiers.
func registerFeeId(marketId, feeId string) {
	if feeId == "" || strings.Contains(feeId, ",") {
		errors.Fail(errors.Validation, "invalid fee id")
	}
	existing := feeList(marketId)
	for _, f := range existing {
		if f == feeId {
			return
		}
	}
	if len(existing) >= MaxFeeTiers {
		errors.Fail(errors.State, "market has the maximum number of fee tiers")
	}
	existing = append(existing, feeId)
	marketFees.Set(marketId, strings.Join(existing, ","))
}

// hasFeeTier reports whether a market has a fee tier. A market without a
// registered tier has the default tier that canonicalFeeId reports.
func hasFeeTier(marketId, feeId string) bool {
	if feeId == canonicalFeeId(marketId) {
		return true
	}
	for _, f := range feeList(marketId) {
		if f == feeId {
			return true
		}
	}
	return false
}

// requireDeploymentRealm restricts an entry point to the deployment realms.
func requireDeploymentRealm(cur realm) {
	if !isDeploymentRealm(cur.Previous().PkgPath()) {
		errors.Fail(errors.Unauthorized, "caller is not a deployment realm")
	}
}

func syncPools(cur realm, m *Market) {
	for _, feeId := range feeList(m.Id) {
		id0, id1, fee, poolId := amm.PoolKey(m.Id, m.NoId, feeId)
		_ = id0
		_ = id1
		_ = fee
		amm.SyncMarket(cross(cur), poolId, m.Close, m.Resolved)
	}
}

// MarketCount returns the number of markets.
func MarketCount() int {
	return marketCount
}

// MarketAt returns the market id at a creation index.
func MarketAt(i int) (string, bool) {
	v := marketIndex.Get(indexKey(i))
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// WinningId returns the id of the winning side once a market resolved.
func WinningId(marketId string) string {
	m := getMarket(marketId)
	if m.Outcome {
		return m.Id
	}
	return m.NoId
}

// ImpliedYesOdds returns the pot split that the parimutuel style odds imply,
// expressed as the NO share of total supply.
func ImpliedYesOdds(marketId string) int64 {
	m := getMarket(marketId)
	yesSupply := shares.TotalSupply(m.Id)
	noSupply := shares.TotalSupply(m.NoId)
	total := math.Add(yesSupply, noSupply)
	if total.IsZero() {
		return 5000
	}
	return math.ToInt64(math.MulDiv(noSupply, math.I64(math.BPS), total))
}

// reserveOf returns the collateral this realm accounts for.
func reserveOf(denom string) int64 {
	v := reserves.Get(denom)
	if v == nil {
		return 0
	}
	return v.(int64)
}

func setReserve(denom string, amount int64) {
	if amount <= 0 {
		reserves.Remove(denom)
		return
	}
	reserves.Set(denom, amount)
}

// isDeploymentRealm reports whether a package path is one of the deployment
// realms, which transfer collateral into custody and credit it before a mint.
func isDeploymentRealm(path string) bool {
	switch path {
	case shares.RouterPath, shares.GaspPath, shares.PammPath, shares.OrderbookPath,
		shares.PmRouterPath, shares.ResolverPath:
		return true
	}
	return false
}

// requireReceiver checks a destination before anything moves. A MsgCall passes
// it as a string that nothing checks, so it must be a canonical address
// (errors.RequireAddress). A deployment realm passes its own address, its
// runtime caller, a stored role or a checked destination. Here we only
// reject an empty address on those calls.
func requireReceiver(cur realm, to address) {
	if !isDeploymentRealm(cur.Previous().PkgPath()) {
		errors.RequireAddress("receiver", to)
	} else if to == (address("")) {
		errors.Fail(errors.Validation, "invalid receiver address")
	}
}

// isMarketFactory reports whether a package path is one of the deployment
// realms that open markets for their callers with CreateMarketFor.
func isMarketFactory(path string) bool {
	switch path {
	case shares.RouterPath, shares.GaspPath, shares.ResolverPath:
		return true
	}
	return false
}

// takePayment accepts the collateral that a mint spends. A listed deployment
// realm transferred the coins in and called Credit before this call, so the
// reserve already holds them. Otherwise the caller must be a direct user call
// that carries the coins: in a MsgCall the chain credits them to this realm
// before execution, and the reserve grows by the amount here. A MsgRun script
// also reports its coins in OriginSend, but they stay with the script's
// caller, so IsUserCall is required rather than IsUser. The user must send
// exactly the amount, in ugnot only, so nothing is left here outside the
// reserve. Every other caller aborts. The mint spends the whole amount in the
// same call, so no collateral waits in the reserve for a later call.
//
// It reports whether a user paid. The entry point then calls
// runtime.AssertOriginCall in its own body, because that assertion counts call
// frames and fails from inside a helper. It runs at the end of the body: a
// message is atomic, so its failure reverts everything the call did.
func takePayment(cur realm, amount *uint256.Uint) bool {
	prev := cur.Previous()
	if isDeploymentRealm(prev.PkgPath()) {
		return false
	}
	if !prev.IsUserCall() {
		errors.Fail(errors.Unauthorized, "collateral can only be paid by a direct user call or a deployment realm")
	}
	sent := uint256.Zero()
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != CollateralUgnot {
			errors.Fail(errors.Transfer, "the call sent a coin other than the collateral")
		}
		sent = math.Add(sent, uint256.NewUint(uint64(coin.Amount)))
	}
	if !sent.Eq(amount) {
		errors.Fail(errors.Transfer, "the call must send exactly the collateral it spends")
	}
	setReserve(CollateralUgnot, reserveOf(CollateralUgnot)+math.ToInt64(amount))
	return true
}

// Credit credits collateral that a deployment realm transferred into custody.
// The deployment realm spends it in the same call, with one of the entry
// points that mint.
func Credit(cur realm, amount *uint256.Uint) {
	if !isDeploymentRealm(unsafe.PreviousRealm().PkgPath()) {
		errors.Fail(errors.Unauthorized, "unauthorized credit")
	}
	if amount.IsZero() {
		return
	}
	setReserve(CollateralUgnot, reserveOf(CollateralUgnot)+math.ToInt64(amount))
}

// ReserveOf returns the collateral the realm accounts for.
func ReserveOf(denom string) int64 {
	return reserveOf(denom)
}

// FreeReserve returns the reserve of a denom minus everything the realm owes in
// it. Every mint is paid in the call that makes it, so the free reserve is zero
// after every message; a negative value would be a shortfall.
func FreeReserve(denom string) int64 {
	return reserveOf(denom) - math.ToInt64(owedTotal(denom))
}

// bank returns the realm banker used for collateral custody.
func bank(cur realm) banker.Banker {
	return banker.NewBanker(banker.BankerTypeRealmSend, cur)
}

// selfCoin returns the realm balance of a denom.
func selfCoin(cur realm, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(thisAddr(), denom)
}

// sendCoins transfers denom from the realm to the recipient.
func sendCoins(cur realm, to address, denom string, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	if reserveOf(denom) < n {
		errors.Fail(errors.Transfer, "reserve below payout")
	}
	if selfCoin(cur, denom) < n {
		errors.Fail(errors.Transfer, "realm balance below payout")
	}
	setReserve(denom, reserveOf(denom)-n)
	bank(cur).SendCoins(thisAddr(), to, chain.NewCoins(chain.NewCoin(denom, n)))
}

// owedTotal returns everything the realm owes in a denom: the collateral that
// unresolved markets lock and what resolved markets still owe the winners who
// have not claimed. A claim lowers the CollateralLocked of a resolved market,
// so the field is the unclaimed part in both cases.
func owedTotal(denom string) *uint256.Uint {
	total := uint256.Zero()
	markets.Iterate("", "", func(key string, value any) bool {
		m := value.(*Market)
		if m.Collateral == denom {
			total = math.Add(total, m.CollateralLocked)
		}
		return false
	})
	return total
}

// requireBacked verifies that the reserve covers everything the realm owes in
// the denom plus the requested extra amount. This is the invariant that
// replaces msg.value accounting: coins must physically exist in the realm
// before shares are minted.
func requireBacked(cur realm, denom string, extra *uint256.Uint) {
	required := math.Add(owedTotal(denom), extra)
	have := uint256.NewUint(uint64(reserveOf(denom)))
	if have.Lt(required) {
		errors.Fail(errors.Transfer, "collateral not deposited for the call")
	}
}

// ApplyFeeBps takes a fee from gross and returns the net amount.
func ApplyFeeBps(gross *uint256.Uint, bps int64) (*uint256.Uint, *uint256.Uint) {
	if bps == 0 {
		return gross.Clone(), uint256.Zero()
	}
	fee := math.MulBps(gross, math.I64(bps))
	return math.Sub(gross, fee), fee
}

// feehookConfigOf returns the policy of a market: its own configuration when the
// fee administrator set one, otherwise the default policy.
func feehookConfigOf(marketId string) feehook.Config {
	return GetMarketFeeConfig(marketId)
}

// LockedTotal returns the collateral the realm owes across unresolved markets.
func LockedTotal(denom string) *uint256.Uint {
	total := uint256.Zero()
	markets.Iterate("", "", func(key string, value any) bool {
		m := value.(*Market)
		if m.Collateral == denom && !m.Resolved {
			total = math.Add(total, m.CollateralLocked)
		}
		return false
	})
	return total
}
