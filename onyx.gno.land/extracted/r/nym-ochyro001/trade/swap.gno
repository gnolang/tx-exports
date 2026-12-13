package trade

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-ochyro001/policy"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/router"
)

func resolveTokenPath(sym string) (string, string) {
	s := strings.ToUpper(strings.TrimSpace(sym))
	switch s {
	case SymbolGNOT, "WUGNOT":
		return SymbolGNOT, TokenWUGNOT
	case SymbolGNS:
		return SymbolGNS, TokenGNS
	default:
		return s, ""
	}
}

func buildSingleHopRoute(inPath, outPath string) string {
	return inPath + ":" + outPath + ":" + DefaultFeeTier
}

func resolveBotGrant(v *TradeVault, caller address) *BotKeyGrant {
	raw := v.BotKeys.Get(string(caller))
	if raw == nil {
		panic("[OCHYRO BLOCKED: ERR_UNAUTHORIZED] caller " + string(caller) + " is not an authorized bot key on vault " + v.ID)
	}
	return raw.(*BotKeyGrant)
}

func tokenVaultBalance(v *TradeVault, normSym string) int64 {
	if normSym == SymbolGNOT {
		return v.WugnotBalance
	}
	if normSym == SymbolGNS {
		return v.GnsBalance
	}
	return 0
}

type swapEvalResult struct {
	verdict       policy.Verdict
	code          string
	inSym         string
	outSym        string
	inPath        string
	outPath       string
	pair          string
	routeArr      string
	quotedOut     int64
	slippageFloor int64
	gnotVolume    int64
}

// evaluateSwapQuoteAndPolicy is shared by both BotSwap and SimulateBotSwap so
// dry-run previews and live on-chain executions can never disagree.
// Daily and per-trade limits are always denominated accurately in GNOT:
//   - For GNOT -> GNS, gnotVolume = amountIn
//   - For GNS  -> GNOT, gnotVolume = quotedOut (the live GnoSwap GNOT value)
func evaluateSwapQuoteAndPolicy(
	v *TradeVault,
	grant *BotKeyGrant,
	botAddr string,
	tokenInSym string,
	tokenOutSym string,
	amountIn int64,
	height int64,
) swapEvalResult {
	inSym, inPath := resolveTokenPath(tokenInSym)
	outSym, outPath := resolveTokenPath(tokenOutSym)
	pair := inSym + "/" + outSym

	res := swapEvalResult{
		inSym:   inSym,
		outSym:  outSym,
		inPath:  inPath,
		outPath: outPath,
		pair:    pair,
	}

	if inPath == "" || outPath == "" || inSym == outSym {
		res.code = "ERR_PAIR_DENIED"
		res.verdict = policy.Verdict{
			Allowed: false,
			Code:    "ERR_PAIR_DENIED",
			Reason:  "unsupported token pair: " + pair,
		}
		return res
	}
	if amountIn <= 0 {
		res.code = policy.CodeInvalidAmount
		res.verdict = policy.Verdict{
			Allowed: false,
			Code:    policy.CodeInvalidAmount,
			Reason:  "trade amount must be greater than 0",
		}
		return res
	}

	availBal := tokenVaultBalance(v, inSym)
	if amountIn > availBal {
		res.code = policy.CodeInsufficientBalance
		res.verdict = policy.Verdict{
			Allowed: false,
			Code:    policy.CodeInsufficientBalance,
			Reason:  "insufficient " + inSym + " balance inside vault",
		}
		return res
	}

	// Quote live GnoSwap pool before policy check so GNS -> GNOT swaps are
	// measured in true GNOT-equivalent value against the owner's GNOT caps.
	res.routeArr = buildSingleHopRoute(inPath, outPath)
	_, quotedStr, err := router.DrySwapRoute(inPath, outPath, strconv.FormatInt(amountIn, 10), "EXACT_IN", res.routeArr, "100", "0")
	if err != nil {
		res.code = "ERR_QUOTE_FAILED"
		res.verdict = policy.Verdict{
			Allowed: false,
			Code:    "ERR_QUOTE_FAILED",
			Reason:  "GnoSwap quote failed: " + err.Error(),
		}
		return res
	}
	quotedOut, err := strconv.ParseInt(quotedStr, 10, 64)
	if err != nil || quotedOut <= 0 {
		res.code = "ERR_QUOTE_FAILED"
		res.verdict = policy.Verdict{
			Allowed: false,
			Code:    "ERR_QUOTE_FAILED",
			Reason:  "invalid GnoSwap quote: " + quotedStr,
		}
		return res
	}
	res.quotedOut = quotedOut
	res.slippageFloor = (quotedOut * (10000 - grant.MaxSlippageBps)) / 10000
	if res.slippageFloor < 1 {
		res.slippageFloor = 1
	}

	if inSym == SymbolGNOT {
		res.gnotVolume = amountIn
	} else {
		res.gnotVolume = quotedOut
	}

	// Pass res.gnotVolume as both available balance (already verified above on
	// input token) and spend amount so p/policy checks GNOT caps & rolling 24h window.
	verdict := policy.EvaluateSpend(
		grant.Policy,
		grant.Window,
		res.gnotVolume,
		v.Frozen,
		height,
		policy.SessionContext{
			IsNativeSession: false,
			SessionPubKey:   botAddr,
		},
		pair,
		res.gnotVolume,
	)
	code := verdict.Code
	if !verdict.Allowed && code == policy.CodeRecipientDenied {
		code = "ERR_PAIR_DENIED"
	}
	res.verdict = verdict
	res.code = code
	return res
}

// BotSwap executes a real cross-realm swap on GnoSwap using vault funds under
// the calling Bot Key's strict Trade-Only limits (Trade = YES, Withdraw = NEVER).
// 100% of swapped output tokens stay locked inside the vault.
func BotSwap(
	cur realm,
	vaultID string,
	tokenInSym string,
	tokenOutSym string,
	amountIn int64,
	minAmountOut int64,
	memo string,
) string {
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	grant := resolveBotGrant(v, caller)
	height := runtime.ChainHeight()

	// 1. Evaluate GnoSwap quote + GNOT-denominated policy guardrails.
	ev := evaluateSwapQuoteAndPolicy(v, grant, string(caller), tokenInSym, tokenOutSym, amountIn, height)
	if !ev.verdict.Allowed {
		panic("[OCHYRO BLOCKED: " + ev.code + "] " + ev.verdict.Reason)
	}

	// 2. Enforce BOTH caller's off-chain minAmountOut (anti-sandwich) and owner's on-chain slippage floor.
	effectiveMinOut := ev.slippageFloor
	if minAmountOut > effectiveMinOut {
		effectiveMinOut = minAmountOut
	}
	if ev.quotedOut < effectiveMinOut {
		panic("[OCHYRO BLOCKED: ERR_SLIPPAGE_EXCEEDED] live GnoSwap quote below minimum output protection")
	}

	// 3. Measure exact pre-swap balances, approve GnoSwap router, execute swap, reset allowance to 0.
	realmAddr := cur.Address()
	routerAddr := chain.PackageAddress("gno.land/r/gnoswap/router")
	deadline := time.Now().Unix() + 300

	var inBefore, outBefore int64
	if ev.inSym == SymbolGNOT {
		inBefore = wugnot.BalanceOf(realmAddr)
		outBefore = gns.BalanceOf(realmAddr)
		wugnot.Approve(cross(cur), routerAddr, amountIn)
	} else {
		inBefore = gns.BalanceOf(realmAddr)
		outBefore = wugnot.BalanceOf(realmAddr)
		gns.Approve(cross(cur), routerAddr, amountIn)
	}

	_, outGotStr := router.ExactInSingleSwapRoute(
		cross(cur),
		ev.inPath,
		ev.outPath,
		strconv.FormatInt(amountIn, 10),
		ev.routeArr,
		strconv.FormatInt(effectiveMinOut, 10),
		"0",
		deadline,
		"",
	)

	// Clear any residual router allowance immediately (defense-in-depth).
	if ev.inSym == SymbolGNOT {
		wugnot.Approve(cross(cur), routerAddr, 0)
	} else {
		gns.Approve(cross(cur), routerAddr, 0)
	}

	outGot, err := strconv.ParseInt(outGotStr, 10, 64)
	if err != nil || outGot < effectiveMinOut {
		panic("[OCHYRO BLOCKED: ERR_SLIPPAGE_EXCEEDED] swap output below slippage protection")
	}

	// 4. Verify exact on-chain balance conservation (zero leakage outside vault).
	var actualIn, actualOut, actualGnotVol int64
	if ev.inSym == SymbolGNOT {
		inAfter := wugnot.BalanceOf(realmAddr)
		outAfter := gns.BalanceOf(realmAddr)
		actualIn = inBefore - inAfter
		actualOut = outAfter - outBefore
		if actualIn <= 0 || actualIn > amountIn || actualIn > v.WugnotBalance {
			panic("[OCHYRO BLOCKED: ERR_INVARIANT] unexpected GNOT input spent")
		}
		if actualOut < effectiveMinOut {
			panic("[OCHYRO BLOCKED: ERR_INVARIANT] swapped GNS did not settle inside vault")
		}
		v.WugnotBalance -= actualIn
		v.GnsBalance += actualOut
		actualGnotVol = actualIn
	} else {
		inAfter := gns.BalanceOf(realmAddr)
		outAfter := wugnot.BalanceOf(realmAddr)
		actualIn = inBefore - inAfter
		actualOut = outAfter - outBefore
		if actualIn <= 0 || actualIn > amountIn || actualIn > v.GnsBalance {
			panic("[OCHYRO BLOCKED: ERR_INVARIANT] unexpected GNS input spent")
		}
		if actualOut < effectiveMinOut {
			panic("[OCHYRO BLOCKED: ERR_INVARIANT] swapped GNOT did not settle inside vault")
		}
		v.GnsBalance -= actualIn
		v.WugnotBalance += actualOut
		actualGnotVol = actualOut
	}

	// 5. Commit rolling 24h GNOT-denominated volume window and immutable audit receipt.
	policy.ApplySpend(grant.Policy, &grant.Window, height, actualGnotVol)
	v.TotalVolume += actualGnotVol
	v.SwapCount++
	totalSwaps++
	totalVolumeAll += actualGnotVol

	cleanMemo := strings.TrimSpace(memo)
	if cleanMemo == "" {
		cleanMemo = "GnoSwap " + ev.pair + " bot trade"
	}
	evID := appendLog(v, "BOT_SWAP", caller, ev.inSym, ev.outSym, actualIn, actualOut, policy.CodeOK, cleanMemo)
	return "SWAPPED:" + evID + ":" + strconv.FormatInt(actualOut, 10)
}
