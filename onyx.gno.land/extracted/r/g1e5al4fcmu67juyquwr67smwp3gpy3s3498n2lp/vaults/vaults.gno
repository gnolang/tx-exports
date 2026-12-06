package vaults

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
	"gno.land/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/gnoswap_adapter"
)

var (
	admin           address
	realmPkgPath    string
	realmAddr       address
	activeVenue     venue.Venue
	activeVenueAddr address

	defaultBaseToken  = DefaultBaseTokenKey
	defaultQuoteToken = DefaultQuoteTokenKey

	vaultsTree  = avl.NewTree() // zero-padded uint64 key -> *Vault
	nextVaultID uint64 = 1
	totalTrades uint64
	totalFees   int64
)

func init(cur realm) {
	admin = cur.Previous().Address()
	realmPkgPath = cur.PkgPath()
	realmAddr = cur.Address()
	activeVenue = gnoswap_adapter.NewVenue()
	activeVenueAddr = gnoswap_adapter.GetAdapterAddress()
}

// SetVenue sets or updates the execution venue and its spender address.
// Restricted to the realm admin to prevent unauthorized venue substitution.
func SetVenue(cur realm, v venue.Venue, spenderAddr address) {
	if cur.Previous().Address() != admin {
		panic("vaults: admin only")
	}
	if v == nil {
		panic("vaults: nil venue")
	}
	if !spenderAddr.IsValid() || spenderAddr == address("") {
		panic("vaults: invalid venue spender address")
	}
	activeVenue = v
	activeVenueAddr = spenderAddr
}

// SetDefaultTokens allows admin to configure token registry keys before any
// vault is created (primarily for local/test isolation against test GRC20s).
func SetDefaultTokens(cur realm, baseKey, quoteKey string) {
	if cur.Previous().Address() != admin {
		panic("vaults: admin only")
	}
	if nextVaultID != 1 {
		panic("vaults: default tokens locked after first vault")
	}
	if grc20reg.Get(baseKey) == nil || grc20reg.Get(quoteKey) == nil {
		panic("vaults: tokens must be registered in grc20reg")
	}
	if baseKey == quoteKey {
		panic("vaults: base and quote tokens must differ")
	}
	defaultBaseToken = baseKey
	defaultQuoteToken = quoteKey
}

// GetVaultAddress deterministically returns the isolated cur.Sub treasury
// address for vaultID without requiring a crossing frame.
func GetVaultAddress(vaultID uint64) address {
	if vaultID == 0 {
		panic("vaults: invalid vault id")
	}
	subpath := "vault/" + strconv.FormatUint(vaultID, 10)
	return chain.DerivePkgSubAddr(realmPkgPath, subpath)
}

// GetRealmAddress returns the primary host address of this vaults realm (which
// users approve before calling CreateVault or Deposit).
func GetRealmAddress() address {
	return realmAddr
}

// CreateVault creates a new isolated copy-trading vault, validates bounded risk
// guardrails, mints a dedicated cur.Sub treasury, and pulls the leader's
// skin-in-the-game initialDeposit in baseToken (wugnot).
func CreateVault(
	cur realm,
	name string,
	maxTradeBps int64,
	maxSlippageBps int64,
	maxDrawdownBps int64,
	perfFeeBps int64,
	minLeaderDeposit int64,
	initialDeposit int64,
) uint64 {
	if activeVenue == nil {
		panic("vaults: venue not configured")
	}
	name = strings.TrimSpace(name)
	validateVaultName(name)

	risk := venue.RiskConfig{
		MaxTradeBps:      maxTradeBps,
		MaxSlippageBps:   maxSlippageBps,
		MaxDrawdownBps:   maxDrawdownBps,
		PerfFeeBps:       perfFeeBps,
		MinLeaderDeposit: minLeaderDeposit,
	}
	if err := risk.Validate(); err != nil {
		panic(err.Error())
	}
	if initialDeposit < minLeaderDeposit {
		panic(ufmt.Sprintf("vaults: initialDeposit %d below minLeaderDeposit %d", initialDeposit, minLeaderDeposit))
	}

	caller := cur.Previous().Address()
	if !caller.IsValid() || caller == address("") {
		panic("vaults: invalid caller")
	}

	op := venue.OperatorSpec{
		Addr: caller,
		Kind: venue.OperatorKindHuman,
	}
	if err := op.Validate(); err != nil {
		panic(err.Error())
	}

	id := nextVaultID
	nextVaultID++

	subpath := "vault/" + strconv.FormatUint(id, 10)
	sub := cur.Sub(subpath)
	treasury := sub.Address()

	// Pull initialDeposit straight from leader into the vault's isolated sub-treasury.
	grc20reg.TransferFrom(0, cur, defaultBaseToken, caller, treasury, initialDeposit)

	shares := vaultmath.PreviewDeposit(initialDeposit, 0, 0)
	if shares <= 0 {
		panic("vaults: zero initial shares")
	}

	now := time.Now().Unix()
	height := runtime.ChainHeight()
	initNAV := vaultmath.InitialNAVPerShare

	followers := avl.NewTree()
	followers.Set(caller.String(), &FollowerShare{
		Address:        caller,
		Shares:         shares,
		HWMNAVPerShare: initNAV,
		TotalDeposited: initialDeposit,
	})

	v := &Vault{
		ID:                 id,
		Name:               name,
		Subpath:            subpath,
		Treasury:           treasury,
		Leader:             caller,
		Operator:           op,
		Risk:               risk,
		BaseToken:          defaultBaseToken,
		QuoteToken:         defaultQuoteToken,
		Status:             StatusActive,
		TotalShares:        shares,
		InitialNAVPerShare: initNAV,
		PeakNAVPerShare:    initNAV,
		LastNAVPerShare:    initNAV,
		CreatedAt:          now,
		CreatedHeight:      height,
		Followers:          followers,
		Trades:             make([]*TradeRecord, 0),
		NAVHistory: []*NAVPoint{
			{
				Timestamp:   now,
				BlockHeight: height,
				NAVPerShare: initNAV,
				TotalNAV:    initialDeposit,
			},
		},
	}

	vaultsTree.Set(padVaultKey(id), v)

	chain.Emit(
		"VaultCreated",
		"vaultID", strconv.FormatUint(id, 10),
		"leader", caller.String(),
		"treasury", treasury.String(),
		"initialDeposit", strconv.FormatInt(initialDeposit, 10),
	)
	return id
}

// Deposit deposits baseToken (wugnot) into an active vault and mints
// proportional virtual-offset vault shares to the caller.
func Deposit(cur realm, vaultID uint64, amount int64) int64 {
	if amount <= 0 {
		panic("vaults: deposit amount must be positive")
	}
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("vaults: vault is not active")
	}

	caller := cur.Previous().Address()
	totalNAV, _, _, _ := vaultValuation(v)
	shares := vaultmath.PreviewDeposit(amount, totalNAV, v.TotalShares)
	if shares <= 0 {
		panic("vaults: deposit too small for non-zero shares")
	}
	navPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)

	// Pull funds directly from caller into the vault's isolated sub-treasury.
	grc20reg.TransferFrom(0, cur, v.BaseToken, caller, v.Treasury, amount)

	recordDeposit(v, caller, amount, shares, navPerShare)

	chain.Emit(
		"Deposited",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"follower", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"shares", strconv.FormatInt(shares, 10),
	)
	return shares
}

// DepositGNOT accepts native ugnot sent directly by an EOA user, isolates the
// native coins inside the vault's cur.Sub treasury at 1:1 parity with wugnot,
// and mints proportional shares.
//
// Note: wugnot.Deposit on onyx-1 enforces runtime.AssertOriginCall(), so
// cross-realm calls cannot wrap inside DepositGNOT; the web UI and CLI scripts
// bundle wugnot.Deposit + Approve + Deposit atomically when swappable wugnot
// is desired, and WrapReserveWithWugnot allows permissionless 1:1 conversion
// of any native reserve into wugnot.
func DepositGNOT(cur realm, vaultID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("vaults: DepositGNOT requires direct user call")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("vaults: no ugnot attached")
	}
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("vaults: vault is not active")
	}

	// Calculate NAV BEFORE forwarding the newly sent coins into v.Treasury.
	totalNAV, _, _, _ := vaultValuation(v)
	shares := vaultmath.PreviewDeposit(amount, totalNAV, v.TotalShares)
	if shares <= 0 {
		panic("vaults: deposit too small for non-zero shares")
	}
	navPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)

	caller := cur.Previous().Address()
	// BankerTypeOriginSend enforces at the VM keeper level that at most this
	// message's send-envelope leaves cur.Address() into v.Treasury.
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	ob.SendCoins(cur.Address(), v.Treasury, chain.Coins{{"ugnot", amount}})

	recordDeposit(v, caller, amount, shares, navPerShare)

	chain.Emit(
		"DepositedGNOT",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"follower", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"shares", strconv.FormatInt(shares, 10),
	)
	return shares
}

// WrapReserveWithWugnot lets any caller swap wugnot into a vault's treasury in
// exchange for an equal 1:1 amount of native ugnot held in that vault's
// DepositGNOT reserve, making native reserves immediately tradable on GnoSwap.
func WrapReserveWithWugnot(cur realm, vaultID uint64, amount int64) {
	if amount <= 0 {
		panic("vaults: amount must be positive")
	}
	v := mustGetVault(vaultID)
	nativeBal := banker.NewReadonlyBanker().GetCoin(v.Treasury, "ugnot")
	if nativeBal < amount {
		panic("vaults: insufficient native reserve")
	}

	caller := cur.Previous().Address()
	sub := cur.Sub(v.Subpath)

	grc20reg.TransferFrom(0, cur, v.BaseToken, caller, v.Treasury, amount)
	sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	sb.SendCoins(v.Treasury, caller, chain.Coins{{"ugnot", amount}})
}

// Withdraw redeems shares for proportional vault value minus any earned
// High-Water-Mark performance fee paid to the Leader. Withdrawals remain
// enabled in ALL vault states (including PAUSED and STOPPED_DRAWDOWN) so
// user funds can never be locked.
func Withdraw(cur realm, vaultID uint64, shares int64) int64 {
	if shares <= 0 {
		panic("vaults: withdraw shares must be positive")
	}
	v := mustGetVault(vaultID)
	caller := cur.Previous().Address()
	fs := getFollower(v, caller)
	if fs == nil || fs.Shares < shares {
		panic("vaults: insufficient shares")
	}

	sub := cur.Sub(v.Subpath)
	totalNAV, baseBal, nativeBal, quoteBal := vaultValuation(v)
	if totalNAV <= 0 {
		panic("vaults: empty vault")
	}

	grossAssets := vaultmath.PreviewRedeem(shares, totalNAV, v.TotalShares)
	if grossAssets <= 0 {
		panic("vaults: withdrawal rounds to zero")
	}

	navPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
	feeAssets := int64(0)
	netAssets := grossAssets
	if caller != v.Leader && v.Risk.PerfFeeBps > 0 {
		feeAssets, netAssets = vaultmath.CalcHWMPerfFee(grossAssets, fs.HWMNAVPerShare, navPerShare, v.Risk.PerfFeeBps)
	}

	// If liquid base + native cash does not cover grossAssets, liquidate the
	// caller's proportional quote-token exposure via the execution venue.
	proRataQuoteFallback := int64(0)
	liquidAvailable := baseBal + nativeBal
	if grossAssets > liquidAvailable && quoteBal > 0 {
		quoteSlice := vaultmath.MulDivUp(quoteBal, shares, v.TotalShares)
		if quoteSlice > quoteBal {
			quoteSlice = quoteBal
		}
		if quoteSlice > 0 {
			quotedOut, qErr := activeVenue.Quote(v.QuoteToken, v.BaseToken, quoteSlice)
			if qErr == nil && quotedOut > 0 {
				minOut := vaultmath.MinOutputForSlippage(quotedOut, v.Risk.MaxSlippageBps)
				grc20reg.Approve(0, sub, v.QuoteToken, activeVenueAddr, quoteSlice)
				_, sErr := activeVenue.Swap(cross(sub), v.QuoteToken, v.BaseToken, quoteSlice, minOut, v.Treasury)
				grc20reg.Approve(0, sub, v.QuoteToken, activeVenueAddr, 0)
				if sErr == nil {
					totalNAV, baseBal, nativeBal, quoteBal = vaultValuation(v)
					grossAssets = vaultmath.PreviewRedeem(shares, totalNAV, v.TotalShares)
					if caller != v.Leader && v.Risk.PerfFeeBps > 0 {
						navPerShare = vaultmath.NAVPerShare(totalNAV, v.TotalShares)
						feeAssets, netAssets = vaultmath.CalcHWMPerfFee(grossAssets, fs.HWMNAVPerShare, navPerShare, v.Risk.PerfFeeBps)
					} else {
						feeAssets = 0
						netAssets = grossAssets
					}
					liquidAvailable = baseBal + nativeBal
				} else {
					proRataQuoteFallback = vaultmath.MulDivDown(quoteBal, shares, v.TotalShares)
				}
			} else {
				proRataQuoteFallback = vaultmath.MulDivDown(quoteBal, shares, v.TotalShares)
			}
		}
	}

	// Clamp liquid payouts to available cash if venue unwind could not run.
	if grossAssets > liquidAvailable {
		grossAssets = liquidAvailable
		if caller != v.Leader && v.Risk.PerfFeeBps > 0 {
			feeAssets, netAssets = vaultmath.CalcHWMPerfFee(grossAssets, fs.HWMNAVPerShare, navPerShare, v.Risk.PerfFeeBps)
		} else {
			feeAssets = 0
			netAssets = grossAssets
		}
	}

	// Update share accounting before outward transfers (CEI pattern).
	fs.Shares -= shares
	v.TotalShares -= shares
	fs.TotalWithdrawn += netAssets
	if fs.Shares == 0 {
		fs.HWMNAVPerShare = 0
	}
	v.TotalPerfFeesPaid += feeAssets
	totalFees += feeAssets

	// Pay performance fee to Leader and net payout to caller from v.Treasury.
	if feeAssets > 0 {
		paidFee, _ := sendBaseOrNative(0, sub, v.Treasury, v.Leader, v.BaseToken, feeAssets, &baseBal, &nativeBal)
		if paidFee != feeAssets {
			panic("vaults: insufficient treasury for fee payout")
		}
	}
	if netAssets > 0 {
		paidNet, _ := sendBaseOrNative(0, sub, v.Treasury, caller, v.BaseToken, netAssets, &baseBal, &nativeBal)
		if paidNet != netAssets {
			panic("vaults: insufficient treasury for net payout")
		}
	}
	if proRataQuoteFallback > 0 {
		grc20reg.Transfer(0, sub, v.QuoteToken, caller, proRataQuoteFallback)
	}

	// Refresh NAV checkpoint if shares remain.
	if v.TotalShares > 0 {
		afterNAV, _, _, _ := vaultValuation(v)
		v.LastNAVPerShare = vaultmath.NAVPerShare(afterNAV, v.TotalShares)
	} else {
		v.LastNAVPerShare = vaultmath.InitialNAVPerShare
	}

	chain.Emit(
		"Withdrawn",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"follower", caller.String(),
		"shares", strconv.FormatInt(shares, 10),
		"netAssets", strconv.FormatInt(netAssets, 10),
		"feeAssets", strconv.FormatInt(feeAssets, 10),
	)
	return netAssets
}

// ExecuteTrade executes an atomic DEX swap through the vault's configured Venue.
// Only the vault's authorized Operator (human Leader in Phase 1, or autonomous
// Grid Bot realm in Phase 2) may call ExecuteTrade.
func ExecuteTrade(cur realm, vaultID uint64, zeroForOne bool, amountIn int64) int64 {
	if amountIn <= 0 {
		panic("vaults: trade amountIn must be positive")
	}
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("vaults: vault is not active")
	}

	caller := cur.Previous().Address()
	if caller != v.Operator.Addr {
		panic("vaults: unauthorized operator")
	}

	tokenIn, tokenOut := v.BaseToken, v.QuoteToken
	if !zeroForOne {
		tokenIn, tokenOut = v.QuoteToken, v.BaseToken
	}

	navBefore, baseBal, _, quoteBal := vaultValuation(v)
	if zeroForOne && baseBal < amountIn {
		panic("vaults: insufficient wugnot balance for trade")
	}
	if !zeroForOne && quoteBal < amountIn {
		panic("vaults: insufficient quote token balance for trade")
	}

	// Compute trade value in baseToken terms and enforce MaxTradeBps cap.
	tradeValueInBase := amountIn
	if !zeroForOne {
		val, err := activeVenue.Quote(tokenIn, v.BaseToken, amountIn)
		if err != nil || val <= 0 {
			panic("vaults: failed to value trade input")
		}
		tradeValueInBase = val
	}
	if !vaultmath.CheckTradeSizeCap(tradeValueInBase, navBefore, v.Risk.MaxTradeBps) {
		panic(ufmt.Sprintf("vaults: trade value %d exceeds maxTradeBps %d of NAV %d", tradeValueInBase, v.Risk.MaxTradeBps, navBefore))
	}

	// Live benchmark quote & slippage guardrail.
	quotedOut, err := activeVenue.Quote(tokenIn, tokenOut, amountIn)
	if err != nil || quotedOut <= 0 {
		panic("vaults: venue quote failed")
	}
	minOut := vaultmath.MinOutputForSlippage(quotedOut, v.Risk.MaxSlippageBps)
	if minOut <= 0 {
		panic("vaults: zero minOut")
	}

	// Mint sub-realm identity, approve exact trade input, execute swap, clear residual allowance.
	sub := cur.Sub(v.Subpath)
	grc20reg.Approve(0, sub, tokenIn, activeVenueAddr, amountIn)
	amountOut, swapErr := activeVenue.Swap(cross(sub), tokenIn, tokenOut, amountIn, minOut, v.Treasury)
	grc20reg.Approve(0, sub, tokenIn, activeVenueAddr, 0)
	if swapErr != nil {
		panic("vaults: swap failed: " + swapErr.Error())
	}
	if amountOut < minOut {
		panic(ufmt.Sprintf("vaults: slippage exceeded: got %d < minOut %d", amountOut, minOut))
	}

	navAfter, _, _, _ := vaultValuation(v)
	navPerShareAfter := vaultmath.NAVPerShare(navAfter, v.TotalShares)
	v.LastNAVPerShare = navPerShareAfter
	if navPerShareAfter > v.PeakNAVPerShare {
		v.PeakNAVPerShare = navPerShareAfter
	}

	now := time.Now().Unix()
	height := runtime.ChainHeight()
	v.TotalTrades++
	totalTrades++

	v.Trades = append(v.Trades, &TradeRecord{
		ID:          v.TotalTrades,
		Timestamp:   now,
		BlockHeight: height,
		Operator:    caller,
		TokenIn:     tokenIn,
		TokenOut:    tokenOut,
		AmountIn:    amountIn,
		QuotedOut:   quotedOut,
		AmountOut:   amountOut,
		MinOut:      minOut,
		NAVBefore:   navBefore,
		NAVAfter:    navAfter,
	})
	appendNAVPoint(v, now, height, navPerShareAfter, navAfter)

	chain.Emit(
		"TradeExecuted",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"operator", caller.String(),
		"tokenIn", tokenIn,
		"tokenOut", tokenOut,
		"amountIn", strconv.FormatInt(amountIn, 10),
		"amountOut", strconv.FormatInt(amountOut, 10),
		"navAfter", strconv.FormatInt(navAfter, 10),
	)
	return amountOut
}

// TriggerDrawdownGuard is permissionless (callable by the off-chain Keeper Bot
// or any user). It independently re-verifies live vault valuation via
// activeVenue.Quote on-chain, reverts if drawdown has NOT breached
// maxDrawdownBps, freezes trading (STOPPED_DRAWDOWN), and attempts to unwind
// quote-token exposure back into baseToken (wugnot).
func TriggerDrawdownGuard(cur realm, vaultID uint64) {
	v := mustGetVault(vaultID)
	if v.Status != StatusActive {
		panic("vaults: vault already stopped or paused")
	}

	totalNAV, _, _, quoteBal := vaultValuation(v)
	currentNAVPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
	ddBps := vaultmath.DrawdownBps(v.PeakNAVPerShare, currentNAVPerShare)
	if ddBps < v.Risk.MaxDrawdownBps {
		panic(ufmt.Sprintf("vaults: drawdown %d bps below limit %d bps", ddBps, v.Risk.MaxDrawdownBps))
	}

	v.Status = StatusStoppedDrawdown

	// Best-effort atomic unwind of quote token exposure back into baseToken so
	// followers can withdraw cleanly in wugnot.
	if quoteBal > 0 {
		quotedOut, qErr := activeVenue.Quote(v.QuoteToken, v.BaseToken, quoteBal)
		if qErr == nil && quotedOut > 0 {
			minOut := vaultmath.MinOutputForSlippage(quotedOut, v.Risk.MaxSlippageBps)
			sub := cur.Sub(v.Subpath)
			grc20reg.Approve(0, sub, v.QuoteToken, activeVenueAddr, quoteBal)
			_, _ = activeVenue.Swap(cross(sub), v.QuoteToken, v.BaseToken, quoteBal, minOut, v.Treasury)
			grc20reg.Approve(0, sub, v.QuoteToken, activeVenueAddr, 0)
		}
	}

	afterNAV, _, _, _ := vaultValuation(v)
	afterPerShare := vaultmath.NAVPerShare(afterNAV, v.TotalShares)
	v.LastNAVPerShare = afterPerShare
	appendNAVPoint(v, time.Now().Unix(), runtime.ChainHeight(), afterPerShare, afterNAV)

	chain.Emit(
		"DrawdownTriggered",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"drawdownBps", strconv.FormatInt(ddBps, 10),
		"maxDrawdownBps", strconv.FormatInt(v.Risk.MaxDrawdownBps, 10),
		"triggeredBy", cur.Previous().Address().String(),
	)
}

// SetOperator transfers trading authority to a new Operator (e.g. a Phase 2
// autonomous Grid Trading Bot realm). Only the vault Leader may update it.
func SetOperator(cur realm, vaultID uint64, newOperator address, kind string, pkgPath string) {
	v := mustGetVault(vaultID)
	if cur.Previous().Address() != v.Leader {
		panic("vaults: leader only")
	}
	spec := venue.OperatorSpec{
		Addr:    newOperator,
		PkgPath: strings.TrimSpace(pkgPath),
		Kind:    kind,
	}
	if err := spec.Validate(); err != nil {
		panic(err.Error())
	}
	v.Operator = spec

	chain.Emit(
		"OperatorUpdated",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"operator", newOperator.String(),
		"kind", kind,
		"pkgPath", spec.PkgPath,
	)
}

// SetPaused lets the vault Leader pause or resume trading on an active vault.
// A vault stopped by TriggerDrawdownGuard cannot be unpaused.
func SetPaused(cur realm, vaultID uint64, paused bool) {
	v := mustGetVault(vaultID)
	if cur.Previous().Address() != v.Leader {
		panic("vaults: leader only")
	}
	if v.Status == StatusStoppedDrawdown {
		panic("vaults: drawdown-stopped vault cannot be resumed")
	}
	if paused {
		v.Status = StatusPaused
	} else {
		v.Status = StatusActive
	}
}

// ---------- Read-only JSON Query Endpoints (abci_query vm/qeval) ----------

// GetVaultsJSON returns a JSON array of all vaults with live valuations.
func GetVaultsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	vaultsTree.Iterate("", "", func(_ string, val any) bool {
		v := val.(*Vault)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(formatVaultJSON(v, false))
		return false
	})
	b.WriteString("]")
	return b.String()
}

// GetVaultJSON returns detailed JSON for a single vault including NAV history.
func GetVaultJSON(vaultID uint64) string {
	v := mustGetVault(vaultID)
	return formatVaultJSON(v, true)
}

// GetFollowerJSON returns a follower's share position and current redeemable value.
func GetFollowerJSON(vaultID uint64, addr address) string {
	v := mustGetVault(vaultID)
	totalNAV, _, _, _ := vaultValuation(v)
	navPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
	fs := getFollower(v, addr)
	if fs == nil || fs.Shares == 0 {
		return ufmt.Sprintf(
			`{"vaultId":%d,"address":%s,"shares":0,"hwmNavPerShare":0,"currentNavPerShare":%d,"grossValue":0,"estimatedFee":0,"netValue":0,"totalDeposited":%d,"totalWithdrawn":%d}`,
			vaultID, jsonStr(addr.String()), navPerShare,
			zeroIfNilDeposited(fs), zeroIfNilWithdrawn(fs),
		)
	}
	gross := vaultmath.PreviewRedeem(fs.Shares, totalNAV, v.TotalShares)
	var fee, net int64
	if addr != v.Leader && v.Risk.PerfFeeBps > 0 {
		fee, net = vaultmath.CalcHWMPerfFee(gross, fs.HWMNAVPerShare, navPerShare, v.Risk.PerfFeeBps)
	} else {
		net = gross
	}
	return ufmt.Sprintf(
		`{"vaultId":%d,"address":%s,"shares":%d,"hwmNavPerShare":%d,"currentNavPerShare":%d,"grossValue":%d,"estimatedFee":%d,"netValue":%d,"totalDeposited":%d,"totalWithdrawn":%d}`,
		vaultID, jsonStr(addr.String()), fs.Shares, fs.HWMNAVPerShare, navPerShare, gross, fee, net, fs.TotalDeposited, fs.TotalWithdrawn,
	)
}

// GetTradesJSON returns the JSON array of executed trades for vaultID.
func GetTradesJSON(vaultID uint64) string {
	v := mustGetVault(vaultID)
	var b strings.Builder
	b.WriteString("[")
	for i, tr := range v.Trades {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(
			`{"id":%d,"timestamp":%d,"blockHeight":%d,"operator":%s,"tokenIn":%s,"tokenOut":%s,"amountIn":%d,"quotedOut":%d,"amountOut":%d,"minOut":%d,"navBefore":%d,"navAfter":%d}`,
			tr.ID, tr.Timestamp, tr.BlockHeight, jsonStr(tr.Operator.String()),
			jsonStr(tr.TokenIn), jsonStr(tr.TokenOut),
			tr.AmountIn, tr.QuotedOut, tr.AmountOut, tr.MinOut, tr.NAVBefore, tr.NAVAfter,
		))
	}
	b.WriteString("]")
	return b.String()
}

// ---------- Internal Helpers ----------

func mustGetVault(id uint64) *Vault {
	val := vaultsTree.Get(padVaultKey(id))
	if val == nil {
		panic(ufmt.Sprintf("vaults: vault %d not found", id))
	}
	return val.(*Vault)
}

func getFollower(v *Vault, addr address) *FollowerShare {
	val := v.Followers.Get(addr.String())
	if val == nil {
		return nil
	}
	return val.(*FollowerShare)
}

func zeroIfNilDeposited(fs *FollowerShare) int64 {
	if fs == nil {
		return 0
	}
	return fs.TotalDeposited
}

func zeroIfNilWithdrawn(fs *FollowerShare) int64 {
	if fs == nil {
		return 0
	}
	return fs.TotalWithdrawn
}

func recordDeposit(v *Vault, caller address, amount, shares, navPerShare int64) {
	fs := getFollower(v, caller)
	if fs == nil {
		fs = &FollowerShare{
			Address:        caller,
			Shares:         shares,
			HWMNAVPerShare: navPerShare,
			TotalDeposited: amount,
		}
		v.Followers.Set(caller.String(), fs)
	} else {
		fs.HWMNAVPerShare = vaultmath.UpdateWeightedHWM(fs.Shares, fs.HWMNAVPerShare, shares, navPerShare)
		fs.Shares += shares
		fs.TotalDeposited += amount
	}
	v.TotalShares += shares

	newNAV, _, _, _ := vaultValuation(v)
	v.LastNAVPerShare = vaultmath.NAVPerShare(newNAV, v.TotalShares)
}

func vaultValuation(v *Vault) (totalNAV, baseBal, nativeBal, quoteBal int64) {
	baseTok := grc20reg.MustGet(v.BaseToken)
	quoteTok := grc20reg.MustGet(v.QuoteToken)

	baseBal = baseTok.BalanceOf(v.Treasury)
	nativeBal = banker.NewReadonlyBanker().GetCoin(v.Treasury, "ugnot")
	quoteBal = quoteTok.BalanceOf(v.Treasury)

	quoteValue := int64(0)
	if quoteBal > 0 && activeVenue != nil {
		qVal, err := activeVenue.Quote(v.QuoteToken, v.BaseToken, quoteBal)
		if err != nil {
			panic("vaults: quote valuation failed: " + err.Error())
		}
		quoteValue = qVal
	}

	totalNAV = baseBal + nativeBal + quoteValue
	return totalNAV, baseBal, nativeBal, quoteBal
}

func sendBaseOrNative(_ int, sub realm, from, to address, baseTokenKey string, amount int64, baseBal, nativeBal *int64) (int64, int64) {
	if amount <= 0 {
		return 0, 0
	}
	sentTotal := int64(0)
	if *baseBal > 0 {
		takeBase := amount
		if takeBase > *baseBal {
			takeBase = *baseBal
		}
		if takeBase > 0 {
			grc20reg.Transfer(0, sub, baseTokenKey, to, takeBase)
			*baseBal -= takeBase
			sentTotal += takeBase
		}
	}
	rem := amount - sentTotal
	if rem > 0 && *nativeBal > 0 {
		takeNative := rem
		if takeNative > *nativeBal {
			takeNative = *nativeBal
		}
		if takeNative > 0 {
			sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
			sb.SendCoins(from, to, chain.Coins{{"ugnot", takeNative}})
			*nativeBal -= takeNative
			sentTotal += takeNative
		}
	}
	return sentTotal, amount - sentTotal
}

func appendNAVPoint(v *Vault, ts, height, navPerShare, totalNAV int64) {
	pt := &NAVPoint{
		Timestamp:   ts,
		BlockHeight: height,
		NAVPerShare: navPerShare,
		TotalNAV:    totalNAV,
	}
	if len(v.NAVHistory) >= maxHistoryPts {
		// Retain genesis checkpoint and slide recent points cleanly.
		copy(v.NAVHistory[1:], v.NAVHistory[2:])
		v.NAVHistory[len(v.NAVHistory)-1] = pt
		return
	}
	v.NAVHistory = append(v.NAVHistory, pt)
}

func formatVaultJSON(v *Vault, includeHistory bool) string {
	totalNAV, baseBal, nativeBal, quoteBal := vaultValuation(v)
	currentPerShare := vaultmath.NAVPerShare(totalNAV, v.TotalShares)
	ddBps := vaultmath.DrawdownBps(v.PeakNAVPerShare, currentPerShare)
	roiBps := vaultmath.ROIBps(v.InitialNAVPerShare, currentPerShare)
	quoteValue := totalNAV - baseBal - nativeBal

	var b strings.Builder
	b.WriteString("{")
	b.WriteString(ufmt.Sprintf(`"id":%d,`, v.ID))
	b.WriteString(ufmt.Sprintf(`"name":%s,`, jsonStr(v.Name)))
	b.WriteString(ufmt.Sprintf(`"treasury":%s,`, jsonStr(v.Treasury.String())))
	b.WriteString(ufmt.Sprintf(`"realmAddress":%s,`, jsonStr(realmAddr.String())))
	b.WriteString(ufmt.Sprintf(`"leader":%s,`, jsonStr(v.Leader.String())))
	b.WriteString(ufmt.Sprintf(`"operator":%s,`, jsonStr(v.Operator.Addr.String())))
	b.WriteString(ufmt.Sprintf(`"operatorKind":%s,`, jsonStr(v.Operator.Kind)))
	b.WriteString(ufmt.Sprintf(`"operatorPkgPath":%s,`, jsonStr(v.Operator.PkgPath)))
	b.WriteString(ufmt.Sprintf(`"baseToken":%s,`, jsonStr(v.BaseToken)))
	b.WriteString(ufmt.Sprintf(`"quoteToken":%s,`, jsonStr(v.QuoteToken)))
	b.WriteString(ufmt.Sprintf(`"status":%s,`, jsonStr(v.Status)))
	b.WriteString(ufmt.Sprintf(`"totalShares":%d,`, v.TotalShares))
	b.WriteString(ufmt.Sprintf(`"totalNav":%d,`, totalNAV))
	b.WriteString(ufmt.Sprintf(`"wugnotBalance":%d,`, baseBal))
	b.WriteString(ufmt.Sprintf(`"nativeUgnotBalance":%d,`, nativeBal))
	b.WriteString(ufmt.Sprintf(`"gnsBalance":%d,`, quoteBal))
	b.WriteString(ufmt.Sprintf(`"gnsValueInWugnot":%d,`, quoteValue))
	b.WriteString(ufmt.Sprintf(`"navPerShare":%d,`, currentPerShare))
	b.WriteString(ufmt.Sprintf(`"peakNavPerShare":%d,`, v.PeakNAVPerShare))
	b.WriteString(ufmt.Sprintf(`"drawdownBps":%d,`, ddBps))
	b.WriteString(ufmt.Sprintf(`"roiBps":%d,`, roiBps))
	b.WriteString(ufmt.Sprintf(`"maxTradeBps":%d,`, v.Risk.MaxTradeBps))
	b.WriteString(ufmt.Sprintf(`"maxSlippageBps":%d,`, v.Risk.MaxSlippageBps))
	b.WriteString(ufmt.Sprintf(`"maxDrawdownBps":%d,`, v.Risk.MaxDrawdownBps))
	b.WriteString(ufmt.Sprintf(`"perfFeeBps":%d,`, v.Risk.PerfFeeBps))
	b.WriteString(ufmt.Sprintf(`"minLeaderDeposit":%d,`, v.Risk.MinLeaderDeposit))
	b.WriteString(ufmt.Sprintf(`"totalPerfFeesPaid":%d,`, v.TotalPerfFeesPaid))
	b.WriteString(ufmt.Sprintf(`"totalTrades":%d,`, v.TotalTrades))
	b.WriteString(ufmt.Sprintf(`"followerCount":%d,`, v.Followers.Size()))
	b.WriteString(ufmt.Sprintf(`"createdAt":%d,`, v.CreatedAt))
	b.WriteString(ufmt.Sprintf(`"createdHeight":%d`, v.CreatedHeight))

	if includeHistory {
		b.WriteString(`,"navHistory":[`)
		for i, pt := range v.NAVHistory {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(ufmt.Sprintf(
				`{"timestamp":%d,"blockHeight":%d,"navPerShare":%d,"totalNav":%d}`,
				pt.Timestamp, pt.BlockHeight, pt.NAVPerShare, pt.TotalNAV,
			))
		}
		b.WriteString("]")
	}
	b.WriteString("}")
	return b.String()
}

func validateVaultName(name string) {
	if len(name) == 0 || len(name) > maxVaultNameLen {
		panic("vaults: invalid vault name length")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		if c < 0x20 || c > 0x7e {
			panic("vaults: vault name must be printable ASCII")
		}
	}
}

func padVaultKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(" ")
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
