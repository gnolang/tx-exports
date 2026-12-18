// Unified takers merge two independently indexed books. Existing sweep entry
// points remain pooled-only. Both quotes and executions use this same plan.
package router

import (
	"chain"
	"chain/runtime"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pmrouter"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// A TradeReceipt must fit one 4,096-byte event attribute, including the
// complete order hashes and exact integer prices for every individual fill.
const MaxUnifiedFills = 8
const MaxUnifiedOrderScan = 32

type bookFill struct {
	hash                         string // empty for a pooled level
	priceBps                     int64
	priceShares, priceCollateral *uint256.Uint
	quantity, payment            *uint256.Uint
}

type unifiedBook struct {
	fills                       []bookFill
	truncated                   bool
	quantity, payment, left     *uint256.Uint
	orderQuantity, orderPayment *uint256.Uint
}

// Compare the posted ratios, not the rounded invoice for this particular lot.
// A pooled level wins an exact tie; the order index supplies FIFO within a price.
func pooledFirst(buy bool, bps int64, order bookFill) bool {
	pooled := math.Mul(math.I64(bps), order.priceShares)
	individual := math.Mul(math.I64(math.BPS), order.priceCollateral)
	if buy {
		return pooled.Lte(individual)
	}
	return pooled.Gte(individual)
}

func planUnified(marketId string, yes, buy bool, input *uint256.Uint, limit int64) *unifiedBook {
	p := &unifiedBook{quantity: zero(), payment: zero(), orderQuantity: zero(), orderPayment: zero(), left: input.Clone()}
	if limit <= 0 || limit >= math.BPS {
		return p
	}
	var page orderbook.LevelPage
	if buy {
		page = orderbook.AskPage(marketId, yes, 0, orderbook.MaxSweepLevels)
	} else {
		page = orderbook.BidPage(marketId, yes, 0, orderbook.MaxSweepLevels)
	}
	hashes, more, boundShares, boundCollateral := pmrouter.RoutingOrders(marketId, yes, buy, MaxUnifiedOrderScan)
	// A book whose scan ended is not empty: its unseen entries are priced no
	// better than the last one read. Individual orders can tie that boundary;
	// pooled levels are unique per price, so the next one is a full tick worse.
	bound := bookFill{priceShares: boundShares, priceCollateral: boundCollateral}
	nextBps := page.Next + 1
	if !buy {
		nextBps = page.Next - 1
	}
	levelFits := func(bps int64) bool { return (buy && bps <= limit) || (!buy && bps >= limit) }
	orderFits := func(o bookFill) bool { return pooledFirst(!buy, limit, o) }
	i, j := 0, 0
	for !p.left.IsZero() {
		levelHead, orderHead := i < len(page.Levels), j < len(hashes)
		levelUnseen, orderUnseen := !levelHead && page.More, !orderHead && more
		var f bookFill
		if orderHead {
			f.hash = hashes[j]
			f.priceShares, f.priceCollateral, f.quantity, f.payment = pmrouter.QuoteRoutingOrder(f.hash, p.left)
		}
		// Never jump an unseen head to take a potentially worse quote on the
		// other book. Like a bounded sweep, pass the remainder onward. A
		// listing beyond the taker's limit cannot hide a fill, so it neither
		// stops the plan nor marks it truncated.
		unseenFits := (levelUnseen && levelFits(nextBps)) || (orderUnseen && orderFits(bound))
		if !levelHead && !orderHead {
			p.truncated = unseenFits
			break
		}
		if levelHead && (!orderHead || pooledFirst(buy, page.Levels[i].PriceBps, f)) {
			price := page.Levels[i].PriceBps
			if orderUnseen && orderFits(bound) && !pooledFirst(buy, price, bound) {
				p.truncated = true
				break
			}
			if !levelFits(price) {
				break
			}
			i++
			f = bookFill{priceBps: price, priceShares: math.I64(math.BPS), priceCollateral: math.I64(price)}
			if buy {
				f.quantity, f.payment = orderbook.QuoteAskLevel(marketId, yes, price, p.left)
			} else {
				f.quantity, f.payment = orderbook.QuoteBidLevel(marketId, yes, price, p.left)
			}
		} else {
			if levelUnseen && levelFits(nextBps) && pooledFirst(buy, nextBps, f) {
				p.truncated = true
				break
			}
			if !orderFits(f) {
				break
			}
			j++
		}
		if f.quantity.IsZero() || f.payment.IsZero() {
			continue // dust or an all-or-nothing order that does not fit
		}
		// At the cap, keep skipping unfillable heads within the same scan
		// bounds. Only a real next fill or an eligible unseen boundary cuts us off.
		if len(p.fills) == MaxUnifiedFills {
			p.truncated = true
			break
		}
		p.fills = append(p.fills, f)
		p.quantity = math.Add(p.quantity, f.quantity)
		p.payment = math.Add(p.payment, f.payment)
		if f.hash != "" {
			p.orderQuantity = math.Add(p.orderQuantity, f.quantity)
			p.orderPayment = math.Add(p.orderPayment, f.payment)
		}
		if buy {
			p.left = math.Sub(p.left, f.payment)
		} else {
			p.left = math.Sub(p.left, f.quantity)
		}
	}
	return p
}

func (r *liveBuyRoute) planBooks(marketId string, yes bool, collateral *uint256.Uint, limit int64) {
	p := planUnified(marketId, yes, true, collateral, limit)
	r.unified, r.bookShares, r.bookUsed, r.levels = p, p.quantity, p.payment, len(p.fills)
	if limit <= 0 || limit >= math.BPS {
		r.bookReason = "skipped-by-book-limit"
	} else if p.quantity.IsZero() {
		r.bookReason = "no-fill-at-eligible-levels"
	}
}

// Each venue receives only its invoice. No full-envelope advance or reliance
// on pooled custody balances. A disagreement aborts the whole transaction.
func executeUnifiedBook(cur realm, marketId string, yes, buy bool, to address, p *unifiedBook) {
	for _, f := range p.fills {
		var q, paid *uint256.Uint
		if f.hash == "" {
			if buy {
				sendCoins(cur, orderbookAddr(), f.payment)
			}
			q, paid = orderbook.FillRoutingLevel(cross(cur), marketId, yes, buy, f.priceBps, f.quantity, f.payment, to)
		} else {
			if buy {
				sendCoins(cur, chain.PackageAddress(shares.PmRouterPath), f.payment)
			}
			q, paid = pmrouter.FillRoutingOrder(cross(cur), f.hash, f.quantity, f.payment, to)
		}
		if !q.Eq(f.quantity) || !paid.Eq(f.payment) {
			errors.Fail(errors.State, "book execution differs from invoice")
		}
	}
}

func bookSource(p *unifiedBook, source string) string {
	if p == nil || p.orderQuantity.IsZero() || source != "orderbook" {
		return source
	}
	if p.orderQuantity.Eq(p.quantity) {
		return "orders"
	}
	return "mult"
}

// BuyUnified uses the book ceiling on both books, then the same explicit
// vault, AMM, mint/refund policy as BuyWithPolicy. Book shares and fill count
// include both books. Only the payer can receive a refund.
func BuyUnified(cur realm, marketId string, buyYes bool, collateralIn, minSharesOut int64,
	maxPriceBps int64, to address, allowVaultMint bool, deadline int64) (*uint256.Uint, *uint256.Uint, int, string) {
	collateral := math.Amount("collateralIn", collateralIn)
	minimum := math.Amount("minSharesOut", minSharesOut)
	requirePayment(cur, collateral)
	requireLiveDeadline(deadline)
	caller := callerAddr()
	to = errors.ReceiverOrCaller(to, caller)
	r := executeSweptBuy(cur, marketId, buyYes, collateral, minimum, maxPriceBps, caller, to, allowVaultMint, deadline, true)
	chain.Emit("TradeReceipt", "receipt", liveBuyJSON("receipt", "buy", marketId, buyYes,
		collateral, minimum, maxPriceBps, caller, to, allowVaultMint, deadline, r))
	runtime.AssertOriginCall()
	return r.total(), r.bookShares, r.levels, bookSource(r.unified, r.source())
}

// SellUnified sweeps both bid books and routes remaining shares to the merge
// solver. The minimum applies to combined collateral paid to the recipient.
func SellUnified(cur realm, marketId string, sellYes bool, sharesIn, minOut int64,
	minPriceBps int64, to address, deadline int64) (*uint256.Uint, *uint256.Uint, int, string) {
	requirePayment(cur, zero())
	requireLiveDeadline(deadline)
	runtime.AssertOriginCall()
	return executeSweptSell(cur, marketId, sellYes, sharesIn, minOut, minPriceBps, to, deadline, true)
}

func QuoteBuyUnifiedJSON(marketId string, buyYes bool, collateralIn, maxPriceBps int64,
	account, to address, allowVaultMint bool, deadline int64) string {
	return quotePolicyBuyJSON(marketId, buyYes, collateralIn, maxPriceBps, account, to, allowVaultMint, deadline, true)
}

func QuoteSellUnifiedJSON(marketId string, sellYes bool, sharesIn, minPriceBps int64,
	account, to address, deadline int64) string {
	return quotePolicySellJSON(marketId, sellYes, sharesIn, minPriceBps, account, to, deadline, true, false)
}

// TryQuoteSellUnifiedJSON lets gnoweb render an unavailable sale instead of
// aborting when the remainder cannot be swapped and merged. As for the strict
// quote, callers must supply valid arguments for an open market.
func TryQuoteSellUnifiedJSON(marketId string, sellYes bool, sharesIn, minPriceBps int64,
	account, to address, deadline int64) string {
	return quotePolicySellJSON(marketId, sellYes, sharesIn, minPriceBps, account, to, deadline, true, true)
}

// Keep the legacy route array and schema untouched for pooled-only callers.
func routesJSON(p *unifiedBook, payment, quantity *uint256.Uint, rest ...string) string {
	if p == nil {
		return "\"routes\":" + liveArray(append([]string{liveRouteJSON("book", payment, quantity)}, rest...))
	}
	routes := []string{
		liveRouteJSON("book", math.Sub(payment, p.orderPayment), math.Sub(quantity, p.orderQuantity)),
		liveRouteJSON("orders", p.orderPayment, p.orderQuantity),
	}
	fills := []string{}
	for _, f := range p.fills {
		venue := "book"
		if f.hash != "" {
			venue = "orders"
		}
		fills = append(fills, liveObject(liveText("venue", venue), liveText("orderHash", f.hash),
			liveText("sharesRaw", f.quantity.String()), liveText("collateralRaw", f.payment.String()),
			liveText("priceSharesRaw", f.priceShares.String()), liveText("priceCollateralRaw", f.priceCollateral.String())))
	}
	return "\"routes\":" + liveArray(append(routes, rest...)) + ",\"bookFills\":" + liveArray(fills) + "," + liveBool("bookTruncated", p.truncated)
}
