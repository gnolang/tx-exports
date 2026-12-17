package hocku_credit_demo

import "chain/runtime"

// creditFinanceInvoice advances the spendable share and keeps the invoice's
// reserve split untouched. Receivables enter at advance cost; the discount
// becomes realized yield only when the client repays.
func creditFinanceInvoice(cur realm, entry InvoiceView, advanceBps int64) (InvoiceView, int64) {
	requireCreditStrategy()
	if deployedCreditBorrower == "" || entry.Payee.String() != deployedCreditBorrower {
		panic("credit_borrower_not_allowed")
	}
	if entry.Credit.Financed {
		panic("invoice_financed")
	}
	if entry.ExpiryHeight == 0 {
		panic("invoice_requires_expiry")
	}
	if advanceBps <= 0 || advanceBps > creditMaxAdvanceBps {
		panic("invalid_advance_rate")
	}
	_, spendable := splitAmount(entry.Amount, entry.ReserveBps)
	if spendable == 0 {
		panic("nothing_to_finance")
	}
	advance := mulDivFloor(spendable, advanceBps, fullRate)
	if advance <= 0 {
		panic("advance_too_small")
	}
	if creditPool.totalShares <= 0 {
		panic("credit_pool_unfunded")
	}
	seniorCash := creditSeniorCash()
	if advance > seniorCash {
		panic("insufficient_credit_liquidity")
	}
	minimumCash := mulDivCeil(creditSeniorAssets(), creditMinLiquidityBps, fullRate)
	if seniorCash-advance < minimumCash {
		panic("credit_liquidity_floor")
	}

	height := runtime.ChainHeight()
	entry.Credit = InvoiceCredit{
		Financed: true, Advance: advance, AdvanceBps: advanceBps, FinancedHeight: height,
	}
	creditApplyFinance(advance)
	sendNative(cur, entry.Payee, advance)
	return entry, advance
}

func creditApplyFinance(advance int64) {
	positiveAmount(advance)
	next := creditPool
	next.cash = subtractAmount(next.cash, advance, "insufficient_credit_liquidity")
	next.receivables = addAmount(next.receivables, advance)
	next.financedTotal = addAmount(next.financedTotal, advance)
	creditPool = next
}

// creditMarkDefault writes off the advance after expiry. Junior capital is
// consumed first, so senior NAV is unchanged while coverage lasts.
func creditMarkDefault(cur realm, entry InvoiceView) (InvoiceView, int64) {
	requireCreditStrategy()
	if !entry.Credit.Financed {
		panic("invoice_not_financed")
	}
	if entry.Credit.DefaultedHeight != 0 {
		panic("invoice_already_defaulted")
	}
	height := runtime.ChainHeight()
	if entry.ExpiryHeight == 0 || height < entry.ExpiryHeight {
		panic("invoice_not_expired")
	}
	if effectiveStatus(entry, height) != invoiceExpired {
		panic("invoice_closed")
	}
	absorbed := creditApplyDefault(entry.Credit.Advance)
	entry.Status = invoiceDefaulted
	entry.Credit.DefaultedHeight = height
	return entry, absorbed
}

func creditApplyDefault(advance int64) int64 {
	positiveAmount(advance)
	next := creditPool
	next.receivables = subtractAmount(next.receivables, advance, "invalid_credit_receivables")
	absorbed := next.junior
	if absorbed > advance {
		absorbed = advance
	}
	next.junior = subtractAmount(next.junior, absorbed, "invalid_credit_pool")
	next.realizedLoss = addAmount(next.realizedLoss, advance)
	next.defaultedTotal = addAmount(next.defaultedTotal, advance)
	creditPool = next
	return absorbed
}

// creditRepay routes a financed invoice's spendable share into the pool and
// releases the advance from receivables. The reserve share is still credited
// to the freelancer by the invoice caller.
func creditRepay(cur realm, entry InvoiceView, spendable int64) int64 {
	requireCreditStrategy()
	if !entry.Credit.Financed {
		panic("invoice_not_financed")
	}
	return creditApplyRepayment(spendable, entry.Credit.Advance)
}

func creditApplyRepayment(spendable, advance int64) int64 {
	positiveAmount(spendable)
	positiveAmount(advance)
	if spendable < advance {
		panic("credit_repayment_below_advance")
	}
	next := creditPool
	next.cash = addAmount(next.cash, spendable)
	next.receivables = subtractAmount(next.receivables, advance, "invalid_credit_receivables")
	next.realizedYield = addAmount(next.realizedYield, spendable-advance)
	creditPool = next
	return spendable - advance
}
