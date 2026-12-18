// Explicit wallet execution policy, coherent quotes and transaction receipts.
package router

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// A liveBuyRoute records amounts at the moment each venue executes. Receipts
// never infer an executed route from a quote or a later reserve snapshot.
type liveBuyRoute struct {
	unified                                        *unifiedBook
	bookUsed, bookShares, vaultUsed, vaultShares   *uint256.Uint
	ammUsed, ammShares, mintUsed, mintShares       *uint256.Uint
	refund                                         *uint256.Uint
	levels                                         int
	previousUnlockAt                               int64
	feeBps                                         int64
	bookReason, vaultReason, ammReason, mintReason string
}

func newLiveBuyRoute(marketId string, recipient address) liveBuyRoute {
	poolId, _ := poolFor(marketId)
	return liveBuyRoute{
		bookUsed: zero(), bookShares: zero(), vaultUsed: zero(), vaultShares: zero(),
		ammUsed: zero(), ammShares: zero(), mintUsed: zero(), mintShares: zero(), refund: zero(),
		previousUnlockAt: liveUnlockAt(marketId, recipient),
		feeBps:           amm.CurrentFeeBps(poolId, nowUnix()),
	}
}

func (r liveBuyRoute) total() *uint256.Uint {
	return math.Add(math.Add(r.bookShares, r.vaultShares), math.Add(r.ammShares, r.mintShares))
}

func (r liveBuyRoute) source() string {
	sources := 0
	source := "none"
	for i, amount := range []*uint256.Uint{r.bookShares, r.vaultShares, r.ammShares, r.mintShares, r.refund} {
		if !amount.IsZero() {
			sources++
			source = []string{"orderbook", "otc", "amm", "mint", "refund"}[i]
		}
	}
	if sources > 1 {
		return "mult"
	}
	return source
}

func liveUnlockAt(marketId string, user address) int64 {
	if p := getPositionIfAny(marketId, user); p != nil {
		return p.LastDeposit + p.Cooldown
	}
	return 0
}

// New wallet entry points require a finite expiry. Legacy calls keep their
// existing zero-means-no-deadline convention.
func requireLiveDeadline(deadline int64) {
	if deadline <= 0 || nowUnix() > deadline {
		errors.Fail(errors.Timing, "a future transaction deadline is required")
	}
}

// BuyWithPolicy is the ordinary wallet buy. false disables mint-and-vault on
// chain, including after partial fills. The book ceiling is book-only; the
// aggregate minimum protects total desired shares. Unspent collateral returns
// to the caller, while purchased shares and any explicit vault deposit belong
// to the recipient. true permits a fallback; it does not force a vault deposit.
func BuyWithPolicy(cur realm, marketId string, buyYes bool, collateralIn, minSharesOut int64,
	maxPriceBps int64, to address, allowVaultMint bool, deadline int64) (*uint256.Uint, *uint256.Uint, int, string) {
	collateral := math.Amount("collateralIn", collateralIn)
	minimum := math.Amount("minSharesOut", minSharesOut)
	requirePayment(cur, collateral)
	requireLiveDeadline(deadline)
	caller := callerAddr()
	to = errors.ReceiverOrCaller(to, caller)
	route := executeSweptBuy(cur, marketId, buyYes, collateral, minimum, maxPriceBps, caller, to, allowVaultMint, deadline, false)
	chain.Emit("TradeReceipt", "receipt", liveBuyJSON("receipt", "buy", marketId, buyYes,
		collateral, minimum, maxPriceBps, caller, to, allowVaultMint, deadline, route))
	runtime.AssertOriginCall()
	return route.total(), route.bookShares, route.levels, route.source()
}

// executeSweptBuy is shared with the original BuyWithSweep API, so adding an
// explicit policy does not introduce a second orderbook execution algorithm.
func executeSweptBuy(cur realm, marketId string, buyYes bool, collateral, minimum *uint256.Uint,
	maxPriceBps int64, payer, to address, allowVaultMint bool, deadline int64, unified bool) liveBuyRoute {
	requireBootstrapped(marketId)
	requireOpen(marketId)
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "deadline passed")
	}
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	recordCheckpoint(marketId)
	r := newLiveBuyRoute(marketId, to)
	remaining := collateral.Clone()
	if unified {
		r.planBooks(marketId, buyYes, collateral, maxPriceBps)
		executeUnifiedBook(cur, marketId, buyYes, true, to, r.unified)
		remaining = r.unified.left
	} else if maxPriceBps > 0 && maxPriceBps < math.BPS {
		n := math.ToInt64(collateral)
		if selfCoin() < n {
			errors.Fail(errors.Transfer, "router balance below the sweep size")
		}
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), orderbookAddr(),
			chain.NewCoins(chain.NewCoin(Denom, n)))
		r.bookShares, r.bookUsed, r.levels = orderbook.SweepAsks(cross(cur), marketId, buyYes,
			n, maxPriceBps, 0, to, thisAddr(), deadline)
		remaining = math.Sub(collateral, r.bookUsed)
		if r.bookShares.IsZero() {
			r.bookReason = "no-fill-at-eligible-levels"
		}
	} else {
		r.bookReason = "skipped-by-book-limit"
	}
	if !remaining.IsZero() {
		executeBuyRemainder(cur, marketId, buyYes, remaining, payer, to, allowVaultMint, &r)
	}
	if r.total().Lt(minimum) {
		errors.Fail(errors.Slippage, "insufficient output")
	}
	return r
}

// executeBuyRemainder is the original vault -> AMM -> mint/refund priority.
// A usable AMM consumes the whole remainder; mint cannot follow it in one buy.
func executeBuyRemainder(cur realm, marketId string, buyYes bool, collateral *uint256.Uint,
	payer, to address, allowVaultMint bool, r *liveBuyRoute) {
	r.vaultReason = liveVaultReason(marketId, buyYes, collateral)
	r.vaultShares, r.vaultUsed = sellToVault(cur, marketId, buyYes, collateral, to)
	remaining := math.Sub(collateral, r.vaultUsed)
	if !remaining.IsZero() {
		if !quoteAmmBuy(marketId, buyYes, remaining).IsZero() {
			r.ammUsed = remaining.Clone()
			r.ammShares = mintAndSwap(cur, marketId, buyYes, remaining, to)
			remaining = zero()
		} else {
			r.ammReason = "no-usable-swap"
		}
	}
	if !remaining.IsZero() {
		if allowVaultMint && shouldUseVaultMint(marketId, buyYes) {
			r.mintUsed = remaining.Clone()
			r.mintShares = mintDirect(cur, marketId, buyYes, remaining, payer, to)
		} else {
			r.mintReason = "mint-gate-closed"
			if !allowVaultMint {
				r.mintReason = "disabled-by-policy"
			}
			r.refund = remaining.Clone()
			sendCoins(cur, payer, remaining)
		}
	}
}

// QuoteBuyWithPolicyJSON quotes exactly the policy of BuyWithPolicy. Every raw
// quantity is a canonical decimal string. minSharesOut is selected by the
// client from desiredSharesRaw; the quote never counts forbidden mint shares.
func QuoteBuyWithPolicyJSON(marketId string, buyYes bool, collateralIn, maxPriceBps int64,
	account, to address, allowVaultMint bool, deadline int64) string {
	return quotePolicyBuyJSON(marketId, buyYes, collateralIn, maxPriceBps, account, to, allowVaultMint, deadline, false)
}

func quotePolicyBuyJSON(marketId string, buyYes bool, collateralIn, maxPriceBps int64,
	account, to address, allowVaultMint bool, deadline int64, unified bool) string {
	collateral := math.Amount("collateralIn", collateralIn)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	requireLiveDeadline(deadline)
	errors.RequireAddress("account", account)
	to = errors.ReceiverOrCaller(to, account)
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	r := quoteBookBuy(marketId, buyYes, collateral, maxPriceBps, account, to, allowVaultMint, unified)
	return liveBuyJSON("quote", "buy", marketId, buyYes, collateral, zero(), maxPriceBps,
		account, to, allowVaultMint, deadline, r)
}

func quoteLiveBuy(marketId string, buyYes bool, collateral *uint256.Uint, maxPriceBps int64,
	account, to address, allowVaultMint bool) liveBuyRoute {
	return quoteBookBuy(marketId, buyYes, collateral, maxPriceBps, account, to, allowVaultMint, false)
}

func quoteBookBuy(marketId string, buyYes bool, collateral *uint256.Uint, maxPriceBps int64,
	account, to address, allowVaultMint, unified bool) liveBuyRoute {
	r := newLiveBuyRoute(marketId, to)
	var remaining *uint256.Uint
	if unified {
		r.planBooks(marketId, buyYes, collateral, maxPriceBps)
		remaining = r.unified.left
	} else {
		r.bookShares, remaining = QuoteBuyWithSweep(marketId, buyYes, collateral, maxPriceBps)
		r.bookUsed = math.Sub(collateral, remaining)
	}
	if maxPriceBps <= 0 || maxPriceBps >= math.BPS {
		r.bookReason = "skipped-by-book-limit"
	} else if r.bookShares.IsZero() {
		r.bookReason = "no-fill-at-eligible-levels"
	}
	if !remaining.IsZero() {
		r.vaultReason = liveVaultReason(marketId, buyYes, remaining)
		r.vaultShares, r.vaultUsed = quoteVaultBuy(marketId, buyYes, remaining)
		remaining = math.Sub(remaining, r.vaultUsed)
	}
	if !remaining.IsZero() {
		r.ammShares = quoteAmmBuy(marketId, buyYes, remaining)
		if !r.ammShares.IsZero() {
			r.ammUsed = remaining.Clone()
			remaining = zero()
		} else {
			r.ammReason = "no-usable-swap"
		}
	}
	if !remaining.IsZero() {
		if allowVaultMint && canMintAfterFill(marketId, buyYes, r.vaultShares) {
			requireDepositReceiver(marketId, account, to)
			r.mintUsed, r.mintShares = remaining.Clone(), remaining.Clone()
		} else {
			r.refund = remaining.Clone()
			r.mintReason = "mint-gate-closed"
			if !allowVaultMint {
				r.mintReason = "disabled-by-policy"
			}
		}
	}
	return r
}

func liveVaultReason(marketId string, buyYes bool, collateral *uint256.Uint) string {
	available := getVault(marketId).side(buyYes).forSale()
	if available.IsZero() {
		return "no-sellable-inventory"
	}
	poolId, _ := poolFor(marketId)
	_, _, depth, ready := amm.VaultWindow(poolId)
	if !ready {
		return "history-not-ready"
	}
	if depth.Lt(available) {
		return "insufficient-window-depth"
	}
	fill, _ := quoteVaultBuy(marketId, buyYes, collateral)
	if fill.IsZero() {
		return "input-below-one-share"
	}
	return ""
}

// MintAndVaultWithDeadline explicitly creates both outcome exposures. It does
// not pretend to be a directional purchase and does not depend on fallback
// availability. The existing MintAndVault remains source-compatible.
func MintAndVaultWithDeadline(cur realm, marketId string, collateralIn int64, keepYes bool,
	to address, deadline int64) (*uint256.Uint, *uint256.Uint) {
	collateral := math.Amount("collateralIn", collateralIn)
	requirePayment(cur, collateral)
	requireLiveDeadline(deadline)
	requireBootstrapped(marketId)
	caller := callerAddr()
	to = errors.ReceiverOrCaller(to, caller)
	r := newLiveBuyRoute(marketId, to)
	kept, deposited := mintAndVaultFor(cur, marketId, collateral, keepYes, caller, to)
	r.mintUsed, r.mintShares = collateral.Clone(), kept.Clone()
	chain.Emit("TradeReceipt", "receipt", liveBuyJSON("receipt", "mint-vault", marketId, keepYes,
		collateral, collateral, 0, caller, to, true, deadline, r))
	runtime.AssertOriginCall()
	return kept, deposited
}

func QuoteMintAndVaultJSON(marketId string, collateralIn int64, keepYes bool,
	account, to address, deadline int64) string {
	collateral := math.Amount("collateralIn", collateralIn)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	requireLiveDeadline(deadline)
	errors.RequireAddress("account", account)
	to = errors.ReceiverOrCaller(to, account)
	requireDepositReceiver(marketId, account, to)
	if collateral.IsZero() {
		errors.Fail(errors.Validation, "zero collateral")
	}
	r := newLiveBuyRoute(marketId, to)
	r.mintUsed, r.mintShares = collateral.Clone(), collateral.Clone()
	return liveBuyJSON("quote", "mint-vault", marketId, keepYes, collateral, collateral, 0,
		account, to, true, deadline, r)
}

func liveRouteJSON(venue string, collateral, shareAmount *uint256.Uint) string {
	return liveObject(liveText("venue", venue), liveText("collateralRaw", collateral.String()),
		liveText("sharesRaw", shareAmount.String()))
}

func liveBuyJSON(kind, action, marketId string, buyYes bool, input, minimum *uint256.Uint,
	bookLimit int64, account, to address, allowVaultMint bool, deadline int64, r liveBuyRoute) string {
	unlockAt := r.previousUnlockAt
	cooldown := int64(0)
	if !r.mintShares.IsZero() {
		cooldown = depositCooldown(marketId)
		if next := nowUnix() + cooldown; next > unlockAt {
			unlockAt = next
		}
		if kind == "receipt" {
			unlockAt = liveUnlockAt(marketId, to)
		}
	}
	reasons := []string{}
	for i, reason := range []string{r.bookReason, r.vaultReason, r.ammReason, r.mintReason} {
		if reason != "" {
			reasons = append(reasons, liveObject(liveText("venue", []string{"book", "vault", "amm", "mint"}[i]), liveText("reason", reason)))
		}
	}
	return liveObject(liveNumber("schemaVersion", 1), liveText("kind", kind), liveText("action", action),
		liveText("marketId", marketId), liveText("account", account.String()), liveText("recipient", to.String()),
		liveBool("buyYes", buyYes), liveBool("allowVaultMint", allowVaultMint), liveText("inputRaw", input.String()),
		liveText("minimumOutputRaw", minimum.String()), liveText("refundRaw", r.refund.String()),
		liveText("desiredSharesRaw", r.total().String()), liveText("oppositeVaultSharesRaw", r.mintShares.String()),
		liveText("deadline", strconv.FormatInt(deadline, 10)), liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)),
		liveText("observedAt", strconv.FormatInt(nowUnix(), 10)), liveNumber("bookLimitBps", bookLimit),
		liveFeeJSON(r.feeBps), liveNumber("resolverFeeBps", pamm.ResolverFeeBps(pamm.ResolverOf(marketId))),
		"\"feesRaw\":null", "\"chainFeesExcluded\":true",
		routesJSON(r.unified, r.bookUsed, r.bookShares, liveRouteJSON("vault", r.vaultUsed, r.vaultShares),
			liveRouteJSON("amm", r.ammUsed, r.ammShares), liveRouteJSON("mint", r.mintUsed, r.mintShares)),
		"\"unavailableReasons\":"+liveArray(reasons),
		"\"vault\":"+liveObject(liveBool("oppositeIsYes", !buyYes), liveText("oppositeSharesRaw", r.mintShares.String()),
			liveText("previousUnlockAt", strconv.FormatInt(r.previousUnlockAt, 10)), liveText("unlockAt", strconv.FormatInt(unlockAt, 10)),
			liveText("cooldownSeconds", strconv.FormatInt(cooldown, 10)), liveBool("extendsCooldown", unlockAt > r.previousUnlockAt)))
}

// QuoteSellWithPolicyJSON combines the existing bid sweep and merge solver.
// AMM sharesRaw counts selected shares actually consumed; returned shares of
// both outcomes are separate, so requested sale size is not mistaken for burn.
func QuoteSellWithPolicyJSON(marketId string, sellYes bool, sharesIn, minPriceBps int64,
	account, to address, deadline int64) string {
	return quotePolicySellJSON(marketId, sellYes, sharesIn, minPriceBps, account, to, deadline, false, false)
}

func quotePolicySellJSON(marketId string, sellYes bool, sharesIn, minPriceBps int64,
	account, to address, deadline int64, unified, allowEmpty bool) string {
	input := math.Amount("sharesIn", sharesIn)
	requireBootstrapped(marketId)
	requireOpen(marketId)
	requireLiveDeadline(deadline)
	errors.RequireAddress("account", account)
	to = errors.ReceiverOrCaller(to, account)
	if input.IsZero() {
		errors.Fail(errors.Validation, "zero shares")
	}
	var p *unifiedBook
	var bookOut, remaining *uint256.Uint
	if unified {
		p = planUnified(marketId, sellYes, false, input, minPriceBps)
		bookOut, remaining = p.payment, p.left
	} else {
		bookOut, remaining = QuoteSellWithSweep(marketId, sellYes, input, minPriceBps)
	}
	bookShares := math.Sub(input, remaining)
	ammOut, leftYes, leftNo := zero(), zero(), zero()
	ammShares := remaining.Clone()
	if !remaining.IsZero() {
		var swapAmount, merged *uint256.Uint
		var zeroForOne bool
		if allowEmpty {
			swapAmount, merged, zeroForOne = sellRoute(marketId, sellYes, remaining)
			if merged.IsZero() {
				return ""
			}
		} else {
			swapAmount, merged, zeroForOne = requireSellRoute(marketId, sellYes, remaining)
		}
		poolId, _ := poolFor(marketId)
		swapped := amm.QuoteExactIn(poolId, swapAmount, zeroForOne, nowUnix())
		unswapped := math.Sub(remaining, swapAmount)
		leftYes, leftNo = math.Sub(swapped, merged), math.Sub(unswapped, merged)
		if sellYes {
			leftYes, leftNo = leftNo, leftYes
		}
		ammOut = merged
		if sellYes {
			ammShares = math.Sub(remaining, leftYes)
		} else {
			ammShares = math.Sub(remaining, leftNo)
		}
	}
	poolId, _ := poolFor(marketId)
	return liveSellJSON("quote", marketId, sellYes, input, zero(), minPriceBps, account, to, deadline,
		bookOut, bookShares, ammOut, ammShares, leftYes, leftNo, amm.CurrentFeeBps(poolId, nowUnix()), p)
}

func liveSellJSON(kind, marketId string, sellYes bool, input, minimum *uint256.Uint, bookLimit int64,
	account, to address, deadline int64, bookOut, bookShares, ammOut, ammShares, leftYes, leftNo *uint256.Uint, feeBps int64, p *unifiedBook) string {
	return liveObject(liveNumber("schemaVersion", 1), liveText("kind", kind), liveText("action", "sell"),
		liveText("marketId", marketId), liveText("account", account.String()), liveText("recipient", to.String()),
		liveBool("buyYes", sellYes), liveBool("allowVaultMint", false), liveText("inputRaw", input.String()),
		liveText("inputSharesRaw", input.String()), liveText("minimumOutputRaw", minimum.String()),
		liveText("collateralOutRaw", math.Add(bookOut, ammOut).String()), liveText("desiredSharesRaw", "0"),
		liveText("refundRaw", "0"), liveText("oppositeVaultSharesRaw", "0"),
		liveText("returnedYesRaw", leftYes.String()), liveText("returnedNoRaw", leftNo.String()),
		liveText("deadline", strconv.FormatInt(deadline, 10)), liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)),
		liveText("observedAt", strconv.FormatInt(nowUnix(), 10)), liveNumber("bookLimitBps", bookLimit),
		liveFeeJSON(feeBps), liveNumber("resolverFeeBps", pamm.ResolverFeeBps(pamm.ResolverOf(marketId))),
		"\"feesRaw\":null", "\"chainFeesExcluded\":true",
		routesJSON(p, bookOut, bookShares, liveRouteJSON("amm", ammOut, ammShares)))
}

// emitSaleReceipt is called only after successful SellWithSweep execution.
// Initial wallet balances let it measure exact returned shares without
// changing the merge solver or inferring a fill from the earlier quote.
func emitSaleReceipt(marketId string, sellYes bool, input, minimum *uint256.Uint, bookLimit int64,
	account, to address, deadline int64, bookOut, bookShares, ammOut, ammInput, beforeYes, beforeNo *uint256.Uint, feeBps int64, p *unifiedBook) {
	baseYes, baseNo := beforeYes, beforeNo
	if sellYes {
		baseYes = math.Sub(baseYes, input)
	} else {
		baseNo = math.Sub(baseNo, input)
	}
	leftYes := math.Sub(shares.BalanceOf(account, marketId), baseYes)
	leftNo := math.Sub(shares.BalanceOf(account, pamm.GetNoId(marketId)), baseNo)
	consumed := ammInput.Clone()
	if sellYes {
		consumed = math.Sub(consumed, leftYes)
	} else {
		consumed = math.Sub(consumed, leftNo)
	}
	chain.Emit("TradeReceipt", "receipt", liveSellJSON("receipt", marketId, sellYes, input, minimum,
		bookLimit, account, to, deadline, bookOut, bookShares, ammOut, consumed, leftYes, leftNo, feeBps, p))
}
