package hocku_credit_demo

import (
	"chain"
	"chain/runtime"
	"math/bits"
	"strconv"
)

const (
	creditStrategyID      = "hocku-credit-v1"
	creditMaxAdvanceBps   = 9_000
	creditMinLiquidityBps = 1_000
)

// creditPoolState is an internal strategy. Native cash never leaves the realm
// for an adapter: idle reserve is reclassified into pool cash, and pool cash
// backs either receivables or the senior/junior claims. Receivables are
// carried at advance cost, so unrealized discount cannot be swept.
type creditPoolState struct {
	totalShares    int64
	cash           int64
	junior         int64
	receivables    int64
	realizedYield  int64
	realizedLoss   int64
	financedTotal  int64
	defaultedTotal int64
}

var creditPool creditPoolState
var creditShares = make(map[address]int64)

type CreditPoolView struct {
	Operator           string
	TotalShares        int64
	SeniorAssets       int64
	Cash               int64
	Junior             int64
	Receivables        int64
	RealizedYield      int64
	RealizedLoss       int64
	FinancedTotal      int64
	DefaultedTotal     int64
	CoverageBps        int64
	AvailableLiquidity int64
}

type CreditPositionView struct {
	Owner    address
	Shares   int64
	Value    int64
	Basis    int64
	Eligible int64
}

// mulDivFloor computes floor(a*b/c) without overflowing int64 intermediates.
func mulDivFloor(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("invalid_amount")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("amount_overflow")
	}
	quotient, _ := bits.Div64(hi, lo, uint64(c))
	if quotient > uint64(maxAmount) {
		panic("amount_overflow")
	}
	return int64(quotient)
}

// mulDivCeil is used for the liquidity floor so rounding cannot leave the
// pool below the required fraction. It shares the overflow guard with
// mulDivFloor.
func mulDivCeil(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("invalid_amount")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("amount_overflow")
	}
	quotient, remainder := bits.Div64(hi, lo, uint64(c))
	if remainder != 0 {
		quotient++
	}
	if quotient > uint64(maxAmount) {
		panic("amount_overflow")
	}
	return int64(quotient)
}

func creditSeniorCash() int64 {
	if creditPool.cash < creditPool.junior {
		panic("invalid_credit_pool")
	}
	return creditPool.cash - creditPool.junior
}

func creditSeniorAssets() int64 {
	return addAmount(creditSeniorCash(), creditPool.receivables)
}

func creditCoverageBps() int64 {
	if creditPool.receivables == 0 || creditPool.junior >= creditPool.receivables {
		return fullRate
	}
	return mulDivFloor(creditPool.junior, fullRate, creditPool.receivables)
}

func creditReference(owner address) string {
	return "credit:v1:" + owner.String()
}

func requireCreditStrategy() {
	if deployedStrategyMode != strategyModeCredit || deployedStrategyID != creditStrategyID {
		panic("strategy_binding_mismatch")
	}
}

func requireCreditOperator(operator address) {
	if deployedCreditOperator == "" || operator.String() != deployedCreditOperator {
		panic("credit_operator_only")
	}
}

func requireCreditSolvency(cur realm) {
	if addAmount(cashLiability, creditPool.cash) > nativeCash(cur) {
		panic("insolvent_cash_ledger")
	}
}

func creditSharesForDeposit(amount, totalShares, seniorAssets int64) int64 {
	positiveAmount(amount)
	if totalShares == 0 {
		return amount
	}
	if seniorAssets <= 0 {
		panic("credit_pool_impaired")
	}
	shares := mulDivFloor(amount, totalShares, seniorAssets)
	if shares == 0 {
		panic("credit_deposit_too_small")
	}
	return shares
}

func creditPayoutForShares(shares, totalShares, seniorAssets int64) int64 {
	if shares <= 0 || totalShares <= 0 || seniorAssets <= 0 {
		return 0
	}
	if shares >= totalShares {
		return seniorAssets
	}
	return mulDivFloor(shares, seniorAssets, totalShares)
}

func creditPositionValue(shares int64) int64 {
	return creditPayoutForShares(shares, creditPool.totalShares, creditSeniorAssets())
}

func creditNet(owner address) int64 {
	return creditPositionValue(creditShares[owner])
}

func GetCreditPool() CreditPoolView {
	return CreditPoolView{
		Operator:           deployedCreditOperator,
		TotalShares:        creditPool.totalShares,
		SeniorAssets:       creditSeniorAssets(),
		Cash:               creditPool.cash,
		Junior:             creditPool.junior,
		Receivables:        creditPool.receivables,
		RealizedYield:      creditPool.realizedYield,
		RealizedLoss:       creditPool.realizedLoss,
		FinancedTotal:      creditPool.financedTotal,
		DefaultedTotal:     creditPool.defaultedTotal,
		CoverageBps:        creditCoverageBps(),
		AvailableLiquidity: creditSeniorCash(),
	}
}

func GetCreditPosition(owner address) CreditPositionView {
	value := creditNet(owner)
	basis := positions[owner].basis
	eligible := int64(0)
	if value > basis {
		eligible = value - basis
	}
	return CreditPositionView{
		Owner: owner, Shares: creditShares[owner], Value: value, Basis: basis, Eligible: eligible,
	}
}

// creditDeposit reclassifies idle cash into pool shares. The idle debit and
// the share mint are one transaction: a failed deposit cannot leave either
// ledger changed.
func creditDeposit(cur realm, owner address, amount, minimumOutput int64) string {
	positiveAmount(amount)
	if minimumOutput < 0 || minimumOutput > amount {
		panic("invalid_strategy_limits")
	}
	if creditShares[owner] != 0 {
		panic("credit_position_exists")
	}
	shares := creditSharesForDeposit(amount, creditPool.totalShares, creditSeniorAssets())
	next := creditPool
	next.cash = addAmount(next.cash, amount)
	next.totalShares = addAmount(next.totalShares, shares)
	creditPool = next
	creditShares[owner] = shares

	accountNext := accounts[owner]
	accountNext.idleReserve = subtractAmount(accountNext.idleReserve, amount, "insufficient_idle_balance")
	replaceAccount(cur, owner, accountNext)
	if creditNet(owner) < minimumOutput {
		panic("strategy_deposit_below_minimum")
	}
	return creditReference(owner)
}

// creditRedeem burns shares and reclassifies pool cash to the caller. The
// caller then credits its idle or goal ledger. Pool cash is a strategy asset,
// so no native transfer is needed or permitted here.
func creditRedeem(cur realm, owner address, maximum, minimum int64, full bool) int64 {
	if directOwner(cur) != owner {
		panic("unauthorized")
	}
	requireNoAttachedFunds()
	if minimum < 0 || (!full && (maximum <= 0 || minimum > maximum)) {
		panic("invalid_strategy_limits")
	}
	shares := creditShares[owner]
	if shares <= 0 {
		panic("no_active_position")
	}
	totalShares := creditPool.totalShares
	seniorAssets := creditSeniorAssets()
	if totalShares <= 0 {
		panic("no_active_position")
	}
	if !full && seniorAssets <= 0 {
		panic("strategy_payout_below_minimum")
	}

	redeemShares := shares
	if !full {
		redeemShares = mulDivFloor(maximum, totalShares, seniorAssets)
		if redeemShares > shares {
			redeemShares = shares
		}
		if redeemShares <= 0 {
			panic("strategy_payout_below_minimum")
		}
		payout := creditPayoutForShares(redeemShares, totalShares, seniorAssets)
		if payout < minimum && redeemShares < shares {
			alternative := redeemShares + 1
			alternativePayout := creditPayoutForShares(alternative, totalShares, seniorAssets)
			if alternativePayout <= maximum && alternativePayout >= minimum {
				redeemShares = alternative
			}
		}
	}

	payout := creditPayoutForShares(redeemShares, totalShares, seniorAssets)
	if payout < minimum {
		panic("strategy_payout_below_minimum")
	}
	if !full && payout > maximum {
		panic("invalid_strategy_payout")
	}
	if payout > creditSeniorCash() {
		panic("insufficient_pool_liquidity")
	}
	remainingShares := subtractAmount(totalShares, redeemShares, "invalid_credit_shares")
	if remainingShares == 0 && creditPool.receivables != 0 {
		panic("credit_pool_locked")
	}

	next := creditPool
	next.cash = subtractAmount(next.cash, payout, "insufficient_pool_liquidity")
	next.totalShares = remainingShares
	creditPool = next
	ownerShares := subtractAmount(shares, redeemShares, "invalid_credit_shares")
	if ownerShares == 0 {
		delete(creditShares, owner)
	} else {
		creditShares[owner] = ownerShares
	}
	return payout
}

// DepositJunior attaches operator first-loss capital. The operator is a
// deployment constant; an arbitrary caller cannot donate into or drain the
// junior claim.
func DepositJunior(cur realm, requestID string) {
	runtime.AssertOriginCall()
	operator := directOwner(cur)
	requireCreditStrategy()
	requireCreditOperator(operator)
	amount := requireAttachedNative()
	checkRequest(operator, requestID)
	next := creditPool
	next.cash = addAmount(next.cash, amount)
	next.junior = addAmount(next.junior, amount)
	creditPool = next
	requireCreditSolvency(cur)
	height := runtime.ChainHeight()
	recordOperation(operator, "DepositJunior", "credit", requestID, height)
	chain.Emit("JuniorDeposited", "operator", operator.String(), "asset", nativeDenom,
		"amount", strconv.FormatInt(amount, 10), "junior", strconv.FormatInt(next.junior, 10))
}

// WithdrawJunior is allowed only when no receivable can rely on the buffer.
func WithdrawJunior(cur realm, amount int64, requestID string) {
	operator := directOwner(cur)
	requireNoAttachedFunds()
	requireCreditStrategy()
	requireCreditOperator(operator)
	checkRequest(operator, requestID)
	positiveAmount(amount)
	if creditPool.receivables != 0 {
		panic("credit_receivables_outstanding")
	}
	if amount > creditPool.junior {
		panic("insufficient_junior_balance")
	}
	if amount > creditPool.cash {
		panic("insufficient_pool_liquidity")
	}
	next := creditPool
	next.cash = subtractAmount(next.cash, amount, "insufficient_pool_liquidity")
	next.junior = subtractAmount(next.junior, amount, "insufficient_junior_balance")
	creditPool = next
	sendNative(cur, operator, amount)
	requireCreditSolvency(cur)
	height := runtime.ChainHeight()
	recordOperation(operator, "WithdrawJunior", "credit", requestID, height)
	chain.Emit("JuniorWithdrawn", "operator", operator.String(), "asset", nativeDenom,
		"amount", strconv.FormatInt(amount, 10), "junior", strconv.FormatInt(next.junior, 10))
}

func GetCreditPoolJSON() string {
	view := GetCreditPool()
	return `{"operator":` + strconv.Quote(view.Operator) +
		`,"asset":"ugnot","totalShares":` + quoteInt(view.TotalShares) +
		`,"seniorAssets":` + quoteInt(view.SeniorAssets) +
		`,"cash":` + quoteInt(view.Cash) +
		`,"junior":` + quoteInt(view.Junior) +
		`,"receivables":` + quoteInt(view.Receivables) +
		`,"realizedYield":` + quoteInt(view.RealizedYield) +
		`,"realizedLoss":` + quoteInt(view.RealizedLoss) +
		`,"financedTotal":` + quoteInt(view.FinancedTotal) +
		`,"defaultedTotal":` + quoteInt(view.DefaultedTotal) +
		`,"coverageBps":` + quoteInt(view.CoverageBps) +
		`,"availableLiquidity":` + quoteInt(view.AvailableLiquidity) + `}`
}

func GetCreditPositionJSON(owner address) string {
	view := GetCreditPosition(owner)
	return `{"owner":` + strconv.Quote(view.Owner.String()) +
		`,"asset":"ugnot","shares":` + quoteInt(view.Shares) +
		`,"value":` + quoteInt(view.Value) +
		`,"basis":` + quoteInt(view.Basis) +
		`,"eligible":` + quoteInt(view.Eligible) + `}`
}
