// Bounded, versioned JSON string views for browser clients. They deliberately
// expose canonical decimal amounts instead of the VM's uint256 internals.
package router

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

const FrontendSchemaVersion = 1
const FrontendMaxMarkets = 20
const FrontendMaxBookPositions = 100

// FrontendVersionJSON is a cheap deployment ABI probe. A client must also
// compare chain identity and its deployment manifest's immutable block anchor;
// an ABI version alone cannot distinguish two restarts of the same local chain.
func FrontendVersionJSON() string {
	return liveObject(liveNumber("schemaVersion", FrontendSchemaVersion), liveText("abi", "gauge-live-v1"),
		liveBool("unifiedExecution", true), liveText("pmrouterPath", shares.PmRouterPath),
		liveText("chainId", runtime.ChainID()), liveText("coinDenom", Denom), liveNumber("shareDecimals", 6))
}

func FrontendMarketsJSON(offset, count int) string {
	if offset < 0 || count <= 0 || count > FrontendMaxMarkets {
		errors.Fail(errors.Validation, "offset must be nonnegative and count between 1 and 20")
	}
	items := []string{}
	for _, id := range pamm.Markets(offset, count) {
		items = append(items, FrontendMarketJSON(id))
	}
	return liveObject(liveNumber("schemaVersion", FrontendSchemaVersion), liveNumber("offset", int64(offset)),
		liveNumber("count", int64(len(items))), liveNumber("total", int64(pamm.MarketCount())),
		"\"markets\":"+liveArray(items))
}

func FrontendMarketJSON(marketId string) string {
	m := pamm.MarketInfo(marketId)
	bootstrapped := IsBootstrapped(marketId)
	feeId, spot, fee := "", "null", "null"
	reserveYes, reserveNo, vaultYes, vaultNo := "0", "0", "0", "0"
	if bootstrapped {
		summary := GetMarketSummary(marketId)
		feeId = FeeIdOf(marketId)
		if !summary.ReserveYes.IsZero() && !summary.ReserveNo.IsZero() {
			spot = strconv.FormatInt(summary.PriceBps, 10)
		}
		if summary.FeeBps >= 0 && summary.FeeBps <= 10000 {
			fee = strconv.FormatInt(summary.FeeBps, 10)
		}
		reserveYes, reserveNo = summary.ReserveYes.String(), summary.ReserveNo.String()
		vaultYes, vaultNo = summary.VaultYes.String(), summary.VaultNo.String()
	}
	return liveObject(liveNumber("schemaVersion", FrontendSchemaVersion), liveText("id", m.Id), liveText("noId", m.NoId),
		liveText("description", m.Description), liveText("creator", m.Creator.String()), liveText("resolver", m.Resolver.String()),
		liveText("collateral", m.Collateral), liveText("close", strconv.FormatInt(m.Close, 10)),
		liveBool("resolved", m.Resolved), liveBool("outcome", m.Outcome), liveBool("bootstrapped", bootstrapped),
		liveBool("open", pamm.TradingOpen(marketId)), liveText("feeId", feeId), "\"spotYesBps\":"+spot, "\"feeBps\":"+fee,
		liveNumber("resolverFeeBps", pamm.ResolverFeeBps(m.Resolver)), liveText("reserveYesRaw", reserveYes),
		liveText("reserveNoRaw", reserveNo), liveText("vaultYesRaw", vaultYes), liveText("vaultNoRaw", vaultNo),
		liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)), liveText("observedAt", strconv.FormatInt(nowUnix(), 10)),
		"\"book\":"+liveObject("\"yes\":"+liveBookJSON(marketId, true), "\"no\":"+liveBookJSON(marketId, false)))
}

func liveBookJSON(marketId string, isYes bool) string {
	asks, bids := []string{}, []string{}
	// Sweep views are bounded at MaxSweepLevels before the five displayed
	// levels are selected; do not materialize the unbounded full book.
	for i, level := range orderbook.SweepAskLevels(marketId, isYes, 9999) {
		if i == 5 {
			break
		}
		asks = append(asks, liveObject(liveNumber("priceBps", level.PriceBps), liveText("depthRaw", level.Depth.String())))
	}
	for i, level := range orderbook.SweepBidLevels(marketId, isYes, 1) {
		if i == 5 {
			break
		}
		bids = append(bids, liveObject(liveNumber("priceBps", level.PriceBps), liveText("depthRaw", level.Depth.String())))
	}
	return liveObject("\"asks\":"+liveArray(asks), "\"bids\":"+liveArray(bids))
}

// FrontendPositionJSON includes ordinary token holders, not only depositors.
// Current sale proceeds and rewards are attributed by the vault accounting.
// Cost basis remains a historical-index calculation, not a current-state read.
func FrontendPositionJSON(marketId string, account address) string {
	errors.RequireAddress("account", account)
	p := GetUserFullPosition(marketId, account)
	bootstrapped := IsBootstrapped(marketId)
	remaining, unlockAt := int64(0), int64(0)
	hasYes, hasNo, hasReward := false, false, false
	accountingComplete := true
	saleProceeds, rewards := zero(), zero()
	if bootstrapped {
		remaining = WithdrawCooldownRemaining(marketId, account)
		unlockAt = liveUnlockAt(marketId, account)
		hasYes, hasNo = HasYesDeposit(marketId, account), HasNoDeposit(marketId, account)
		hasReward = HasUnrealizedReward(marketId, account)
		a := VaultAccountingOf(marketId, account)
		accountingComplete, saleProceeds, rewards = a.Complete, a.SaleProceeds, a.Rewards
	}
	book := []string{}
	all := orderbook.PositionsOf(account, FrontendMaxBookPositions+1)
	for i, position := range all {
		if i == FrontendMaxBookPositions {
			break
		}
		if position.MarketId != marketId {
			continue
		}
		book = append(book, liveBookPositionJSON(position))
	}
	resolved, outcome := pamm.ResolvedOf(marketId)
	gross := zero()
	if resolved {
		gross = p.NoBalance
		if outcome {
			gross = p.YesBalance
		}
	}
	net, _ := pamm.ApplyFeeBps(gross, pamm.ResolverFeeBps(pamm.ResolverOf(marketId)))
	return liveObject(liveNumber("schemaVersion", FrontendSchemaVersion), liveText("marketId", marketId), liveText("account", account.String()),
		liveText("walletYesRaw", p.YesBalance.String()), liveText("walletNoRaw", p.NoBalance.String()),
		liveText("vaultYesRaw", p.YesVaultUnits.String()), liveText("vaultNoRaw", p.NoVaultUnits.String()),
		liveText("claimableRaw", p.Claimable.String()), liveText("pendingYesRaw", p.PendingYes.String()), liveText("pendingNoRaw", p.PendingNo.String()),
		liveBool("accountingComplete", accountingComplete), vaultAccountingReason(accountingComplete),
		vaultAccountingAmount("saleProceedsRaw", accountingComplete, saleProceeds),
		vaultAccountingAmount("rewardsRaw", accountingComplete, rewards), "\"costBasisRaw\":null",
		liveText("cooldownRemaining", strconv.FormatInt(remaining, 10)), liveText("unlockAt", strconv.FormatInt(unlockAt, 10)),
		liveBool("hasYesDeposit", hasYes), liveBool("hasNoDeposit", hasNo), liveBool("hasUnrealizedReward", hasReward),
		liveText("redeemableGrossRaw", gross.String()), liveText("redeemableNetRaw", net.String()),
		"\"book\":"+liveArray(book), liveBool("bookTruncated", len(all) > FrontendMaxBookPositions),
		liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)), liveText("observedAt", strconv.FormatInt(nowUnix(), 10)))
}

func liveBookPositionJSON(position orderbook.UserAskView) string {
	return liveObject(liveText("marketId", position.MarketId), liveBool("isYes", position.IsYes), liveBool("isBid", position.IsBid),
		liveNumber("priceBps", position.PriceBps), liveText("poolId", position.PoolId), liveText("unitsRaw", position.Scaled.String()),
		liveText("remainingRaw", position.Withdrawable.String()), liveText("claimableRaw", position.Pending.String()))
}

// FrontendBookPositionsJSON pages every maker position, including positions
// beyond the first hundred global entries in FrontendPositionJSON. Cursors
// are opaque. A requested height does not pin the VM object store. Restart
// pagination if the observed height changes while reading the current page set.
func FrontendBookPositionsJSON(account address, after string, count int) string {
	page := orderbook.PositionsPageOf(account, after, count)
	items := []string{}
	for _, position := range page.Positions {
		items = append(items, liveBookPositionJSON(position))
	}
	cursor := "\"nextCursor\":null"
	if page.HasMore {
		cursor = liveText("nextCursor", page.NextCursor)
	}
	return liveObject(liveNumber("schemaVersion", FrontendSchemaVersion), liveText("account", account.String()),
		"\"positions\":"+liveArray(items), cursor, liveBool("hasMore", page.HasMore),
		liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)),
		liveText("observedAt", strconv.FormatInt(nowUnix(), 10)))
}

func liveObject(fields ...string) string     { return "{" + strings.Join(fields, ",") + "}" }
func liveArray(items []string) string        { return "[" + strings.Join(items, ",") + "]" }
func liveText(key, value string) string      { return liveString(key) + ":" + liveString(value) }
func liveBool(key string, value bool) string { return liveString(key) + ":" + boolString(value) }
func liveNumber(key string, value int64) string {
	return liveString(key) + ":" + strconv.FormatInt(value, 10)
}

// Halted is a routing sentinel, not a 100.01% fee. Closed/halted markets and
// non-AMM routes remain decodable while reporting no usable AMM fee.
func liveFeeJSON(value int64) string {
	if value < 0 || value > 10000 {
		return "\"feeBps\":null"
	}
	return liveNumber("feeBps", value)
}

// strconv.Quote can emit Go-only \\x escapes. JSON requires \\u for control
// bytes; this encoder also preserves user descriptions without interpolation.
func liveString(value string) string {
	var b strings.Builder
	b.WriteString("\"")
	const hex = "0123456789abcdef"
	for _, r := range value {
		switch r {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\b':
			b.WriteString("\\b")
		case '\f':
			b.WriteString("\\f")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if r < 32 {
				b.WriteString("\\u00")
				b.WriteByte(hex[r/16])
				b.WriteByte(hex[r%16])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteString("\"")
	return b.String()
}
