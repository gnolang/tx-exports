// Quotes and portfolio views for the market making router.
//
// PMHookQuoter.sol is a read only contract that answers what a trade would do
// and what a position holds. This file provides the same answers from the
// router realm, which owns the vault state that the quotes depend on.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// See docs/PORTING.md for the adaptation.
package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// BuyQuote is the quote of a buy order.
type BuyQuote struct {
	Shares       *uint256.Uint // total shares the order would receive
	VaultShares  *uint256.Uint // shares that come from the vault
	VaultUsed    *uint256.Uint // collateral the vault would take
	AmmShares    *uint256.Uint // shares that come from the AMM
	MintShares   *uint256.Uint // shares the mint path would deliver
	UsesVault    bool
	UsesAmm      bool
	UsesMint     bool
	Remaining    *uint256.Uint // collateral that no venue can serve
	Source       string
}

// QuoteBootstrapBuy quotes a buy across the vault, the AMM, and the mint path,
// mirroring the order in which Buy executes them. Like QuoteBuy, it applies the
// rule of a vault fill to the pool state of the query.
func QuoteBootstrapBuy(marketId string, buyYes bool, collateral *uint256.Uint) BuyQuote {
	requireBootstrapped(marketId)
	quote := BuyQuote{
		Shares:      zero(),
		VaultShares: zero(),
		VaultUsed:   zero(),
		AmmShares:   zero(),
		MintShares:  zero(),
		Remaining:   zero(),
		Source:      "",
	}

	quote.VaultShares, quote.VaultUsed = quoteVaultBuy(marketId, buyYes, collateral)
	quote.UsesVault = !quote.VaultShares.IsZero()
	remaining := math.Sub(collateral, quote.VaultUsed)
	quote.AmmShares = quoteAmmBuy(marketId, buyYes, remaining)
	quote.UsesAmm = !quote.AmmShares.IsZero()
	quote.Shares = math.Add(quote.VaultShares, quote.AmmShares)
	if quote.UsesAmm {
		remaining = zero()
	}

	// The mint path serves what is left when its gate is open.
	if !remaining.IsZero() {
		if canMintAfterFill(marketId, buyYes, quote.VaultShares) {
			quote.MintShares = remaining.Clone()
			quote.Shares = math.Add(quote.Shares, remaining)
			quote.UsesMint = true
			remaining = zero()
		} else {
			quote.Remaining = remaining.Clone()
		}
	}

	switch {
	case quote.UsesVault && (quote.UsesAmm || quote.UsesMint || !quote.Remaining.IsZero()):
		quote.Source = "mult"
	case quote.UsesVault:
		quote.Source = "otc"
	case quote.UsesAmm:
		quote.Source = "amm"
	case quote.UsesMint:
		quote.Source = "mint"
	case !quote.Remaining.IsZero():
		quote.Source = "refund"
	default:
		quote.Source = "none"
	}
	return quote
}

// SellQuote is the quote of a sell order.
type SellQuote struct {
	Collateral     *uint256.Uint
	BookCollateral *uint256.Uint
	AmmCollateral  *uint256.Uint
	SharesSwapped  *uint256.Uint
	UsesBook       bool
	UsesAmm        bool
	Source         string
}

// QuoteSellWithBootstrap quotes a sell through the AMM and the merge solver, the
// route of Sell (sellRoute): the collateral and the shares the solver swaps.
// Source is "none" when the sale has no route, where Sell aborts.
func QuoteSellWithBootstrap(marketId string, sellYes bool, sharesIn *uint256.Uint) SellQuote {
	requireBootstrapped(marketId)
	quote := SellQuote{
		Collateral:     zero(),
		BookCollateral: zero(),
		AmmCollateral:  zero(),
		SharesSwapped:  zero(),
		Source:         "none",
	}
	swapped, merged, _ := sellRoute(marketId, sellYes, sharesIn)
	if !merged.IsZero() {
		quote.AmmCollateral = merged
		quote.Collateral = merged.Clone()
		quote.SharesSwapped = swapped
		quote.UsesAmm = true
		quote.Source = "amm"
	}
	return quote
}

// QuoteBuyWithSweep quotes the book part of BuyWithSweep, which runs before any
// other venue: the shares the sweep would buy and the collateral it would leave
// for the vault, the AMM, and the mint path. It walks the levels that the sweep
// walks (orderbook.SweepAskLevels): the cheapest active ask levels up to
// maxPriceBps inclusive, at most orderbook.MaxSweepLevels of them. A ceiling
// outside 1 to 9999 skips the book, so the quote buys nothing and leaves the
// whole collateral. Each level prices its lot with its running invoice
// (orderbook.QuoteAskLevel), as SweepAsks does: the credit that earlier fills
// left in the level's cycle counts, and a level that sells nothing is passed
// over. A sweep takes from each level once, so the levels' current invoices
// price the whole walk.
func QuoteBuyWithSweep(marketId string, buyYes bool, collateral *uint256.Uint,
	maxPriceBps int64) (*uint256.Uint, *uint256.Uint) {
	remaining := collateral.Clone()
	sharesOut := zero()
	for _, level := range orderbook.SweepAskLevels(marketId, buyYes, maxPriceBps) {
		if remaining.IsZero() {
			break
		}
		bought, cost := orderbook.QuoteAskLevel(marketId, buyYes, level.PriceBps, remaining)
		sharesOut = math.Add(sharesOut, bought)
		remaining = math.Sub(remaining, cost)
	}
	return sharesOut, remaining
}

// QuoteSellWithSweep quotes the book part of SellWithSweep, which runs before
// any other venue: the collateral the bid levels would pay and the shares they
// would leave for the AMM. It walks the levels that the sweep walks
// (orderbook.SweepBidLevels): the highest active bid levels down to minPriceBps
// inclusive, at most orderbook.MaxSweepLevels of them. A floor outside 1 to 9999
// skips the book, so the quote sells nothing and leaves every share. Each level
// prices its lot with its running invoice (orderbook.QuoteBidLevel), as
// SweepBids does: the fraction of a coin that earlier fills left unpaid in the
// level's cycle counts, and a level that would pay nothing for the shares is
// passed over.
func QuoteSellWithSweep(marketId string, sellYes bool, sharesIn *uint256.Uint,
	minPriceBps int64) (*uint256.Uint, *uint256.Uint) {
	remaining := sharesIn.Clone()
	collateralOut := zero()
	for _, level := range orderbook.SweepBidLevels(marketId, sellYes, minPriceBps) {
		if remaining.IsZero() {
			break
		}
		sold, paid := orderbook.QuoteBidLevel(marketId, sellYes, level.PriceBps, remaining)
		collateralOut = math.Add(collateralOut, paid)
		remaining = math.Sub(remaining, sold)
	}
	return collateralOut, remaining
}

// MarketSummary is the state of a market across every venue. PriceBps is the
// pool's spot price and TwapBps is TwapPriceBps, or 0 while no window
// qualifies. Both are informational: the vault sells at its offer price, which
// GetLiquidityBreakdown reports. VaultYes and VaultNo are the inventories of
// the vault sides, not what the vault can sell now.
type MarketSummary struct {
	MarketId      string
	Description   string
	ReserveYes    *uint256.Uint
	ReserveNo     *uint256.Uint
	PriceBps      int64
	FeeBps        int64
	TwapBps       int64
	VaultYes      *uint256.Uint
	VaultNo       *uint256.Uint
	Budget        *uint256.Uint
	TotalYesUnits *uint256.Uint // units are shares: D of the YES side, rounding dust included
	TotalNoUnits  *uint256.Uint // D of the NO side, rounding dust included
	Close         int64
	Resolved      bool
	Open          bool
	InCloseWindow bool
	BestAskBps    int64
	BestBidBps    int64
	BootstrapOpen bool
}

// GetMarketSummary returns the state of one market in a single record.
func GetMarketSummary(marketId string) MarketSummary {
	requireBootstrapped(marketId)
	m := pamm.GetMarket(marketId)
	v := getVault(marketId)
	poolId, yesIsId0 := poolFor(marketId)
	r0, r1 := amm.Reserves(poolId)
	yesReserve, noReserve := r1, r0
	if yesIsId0 {
		yesReserve, noReserve = r0, r1
	}
	resolved, _ := pamm.ResolvedOf(marketId)
	fee := int64(0)
	if amm.HasHook(poolId) {
		fee = amm.CurrentFeeBps(poolId, nowUnix())
	}
	askBps, _ := orderbook.BestAsk(marketId, true)
	bidBps, _ := orderbook.BestBid(marketId, true)
	out := MarketSummary{
		MarketId:      marketId,
		Description:   m.Description,
		ReserveYes:    yesReserve.Clone(),
		ReserveNo:     noReserve.Clone(),
		PriceBps:      yesSpotPrice(poolId, yesIsId0),
		FeeBps:        fee,
		TwapBps:       TwapPriceBps(marketId),
		VaultYes:      v.yes.total.Clone(),
		VaultNo:       v.no.total.Clone(),
		Budget:        v.Budget.Clone(),
		TotalYesUnits: v.yes.total.Clone(),
		TotalNoUnits:  v.no.total.Clone(),
		Close:         m.Close,
		Resolved:      resolved,
		Open:          pamm.TradingOpen(marketId),
		InCloseWindow: m.Close-nowUnix() <= GetCloseWindowSeconds(marketId),
		BestAskBps:    askBps,
		BestBidBps:    bidBps,
		BootstrapOpen: m.Close >= nowUnix()+BootstrapWindow,
	}
	return out
}

// GetCloseWindowSeconds returns the close window of the market policy.
func GetCloseWindowSeconds(marketId string) int64 {
	return pamm.GetCloseWindow(marketId)
}

// LiquidityBreakdown shows where the depth of one side of a market sits: the
// vault, the AMM, and the leading order book levels. VaultDepth is what the
// vault sells a buyer of the side now (vaultOffer): all but one share of the
// side while the pool's window is ready and covers them, and zero otherwise.
// EffectiveBps is the price in basis points at which the vault sells those
// shares, the price of a fill and of the quote views, or 0 while it sells
// nothing.
type LiquidityBreakdown struct {
	MarketId    string
	BuyYes      bool
	VaultDepth  *uint256.Uint
	AmmDepth    *uint256.Uint
	BookAsk     []LevelView
	BookBid     []LevelView
	EffectiveBps int64
}

// LevelView is one price level of the book.
type LevelView struct {
	PriceBps int64
	Depth    *uint256.Uint
}

// GetLiquidityBreakdown returns the depth a buy of one side would meet.
func GetLiquidityBreakdown(marketId string, buyYes bool) LiquidityBreakdown {
	requireBootstrapped(marketId)
	effective, depth := vaultOffer(marketId, buyYes)
	book := orderbook.GetOrderbook(marketId, buyYes)
	asks := []LevelView{}
	for i := 0; i < len(book.Asks) && i < 5; i++ {
		asks = append(asks, LevelView{PriceBps: book.Asks[i].PriceBps, Depth: book.Asks[i].Depth})
	}
	bids := []LevelView{}
	for i := 0; i < len(book.Bids) && i < 5; i++ {
		bids = append(bids, LevelView{PriceBps: book.Bids[i].PriceBps, Depth: book.Bids[i].Depth})
	}
	poolId, yesIsId0 := poolFor(marketId)
	r0, r1 := amm.Reserves(poolId)
	ammDepth := r1
	if (buyYes && yesIsId0) || (!buyYes && !yesIsId0) {
		ammDepth = r0
	}
	return LiquidityBreakdown{
		MarketId:     marketId,
		BuyYes:       buyYes,
		VaultDepth:   depth,
		AmmDepth:     ammDepth.Clone(),
		BookAsk:      asks,
		BookBid:      bids,
		EffectiveBps: effective,
	}
}

// UserPositionView is the full position of a user in one market.
type UserPositionView struct {
	MarketId      string
	YesBalance    *uint256.Uint
	NoBalance     *uint256.Uint
	YesVaultUnits *uint256.Uint
	NoVaultUnits  *uint256.Uint
	PendingYes    *uint256.Uint
	PendingNo     *uint256.Uint
	Claimable     *uint256.Uint
}

// GetUserFullPosition returns the share balances, the vault units (compounded
// deposits, in shares), and the claimable collateral of a user in one market:
// per side the pending collateral, the unclaimed sale gain and, from the close
// on, the reward not yet realized, also before a transaction has frozen the
// budget (awards).
func GetUserFullPosition(marketId string, user address) UserPositionView {
	m := pamm.GetMarket(marketId)
	p := getPositionIfAny(marketId, user)
	out := UserPositionView{
		MarketId:      marketId,
		YesBalance:    shares.BalanceOf(user, m.Id),
		NoBalance:     shares.BalanceOf(user, m.NoId),
		YesVaultUnits: zero(),
		NoVaultUnits:  zero(),
		PendingYes:    zero(),
		PendingNo:     zero(),
		Claimable:     zero(),
	}
	if p != nil {
		v := getVault(marketId)
		yes, no := awards(marketId, v)
		out.YesVaultUnits = v.yes.compounded(p.yes)
		out.NoVaultUnits = v.no.compounded(p.no)
		out.PendingYes = v.yes.claimable(p.yes, yes)
		out.PendingNo = v.no.claimable(p.no, no)
		out.Claimable = math.Add(out.PendingYes, out.PendingNo)
	}
	return out
}

// GetUserActivePositions returns the markets in which a user holds a vault
// position (Position.hasPosition): a deposit, collateral to claim, or
// share-time that can still earn a reward, also after a full withdrawal. It
// returns at most limit markets.
func GetUserActivePositions(user address, limit int) []string {
	out := []string{}
	suffix := "/" + user.String()
	positions.Iterate("", "", func(key string, value any) bool {
		p := value.(*Position)
		if len(key) <= len(suffix) || key[len(key)-len(suffix):] != suffix {
			return false
		}
		marketId := key[:len(key)-len(suffix)]
		if !p.hasPosition(marketId) {
			return false
		}
		out = append(out, marketId)
		return len(out) >= limit
	})
	return out
}

// GetUserPositionsBatch returns the full position of a user in each market.
func GetUserPositionsBatch(marketIds []string, user address) []UserPositionView {
	out := []UserPositionView{}
	for _, marketId := range marketIds {
		if !markets.Has(marketId) {
			continue
		}
		out = append(out, GetUserFullPosition(marketId, user))
	}
	return out
}

// GetUserAllLimitOrders returns the order book positions of a user.
func GetUserAllLimitOrders(user address, limit int) []orderbook.UserAskView {
	return orderbook.PositionsOf(user, limit)
}

// GetCloseWindow returns the close window of a market in seconds.
func GetCloseWindow(marketId string) int64 {
	return pamm.GetCloseWindow(marketId)
}
