package idox_cdp

import (
	"chain"
	"chain/banker"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

func ensurePoolTree() {
	if lenderBalances == nil {
		lenderBalances = avl.NewTree()
	}
}

func AvailablePoolLiquidity() int64 {
	return poolLiquidity - poolBorrowed
}

// DepositPoolLiquidity lets LPs supply native ugnot for Phase 2 credit lines.
func DepositPoolLiquidity(cur realm, amount int64) {
	if guard.Paused {
		panic("guardrail blocked: protocol is paused")
	}
	if amount <= 0 {
		panic("must send positive ugnot")
	}
	originBanker := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	if originBanker.GetCoin(cur.Address(), "ugnot") < amount {
		panic("insufficient ugnot attached to transaction")
	}
	originBanker.SendCoins(cur.Address(), cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", amount)))

	ensurePoolTree()
	lender := cur.Previous().Address().String()
	prev := int64(0)
	if raw := lenderBalances.Get(lender); raw != nil {
		prev = raw.(int64)
	}
	lenderBalances.Set(lender, prev+amount)
	poolLiquidity += amount
	chain.Emit("cdp_pool_deposited", "lender", lender, "amount", strconv.FormatInt(amount, 10))
}

// WithdrawPoolLiquidity lets LPs withdraw unborrowed ugnot liquidity.
func WithdrawPoolLiquidity(cur realm, amount int64) {
	if amount <= 0 {
		panic("withdraw amount must be positive")
	}
	ensurePoolTree()
	caller := cur.Previous().Address()
	key := caller.String()
	raw := lenderBalances.Get(key)
	if raw == nil || raw.(int64) < amount {
		panic("insufficient lender balance")
	}
	if amount > AvailablePoolLiquidity() {
		panic("insufficient unborrowed pool liquidity")
	}
	lenderBalances.Set(key, raw.(int64)-amount)
	poolLiquidity -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	chain.Emit("cdp_pool_withdrawn", "lender", key, "amount", strconv.FormatInt(amount, 10))
}

// BorrowNativeUgnot draws native ugnot from the liquidity pool against a locked LP vault.
func BorrowNativeUgnot(cur realm, vaultID uint64, amount int64) {
	if guard.Paused {
		panic("guardrail blocked: CDP borrowing is paused")
	}
	if amount <= 0 || amount > guard.MaxSingleMint {
		panic("guardrail blocked: invalid amount or exceeds single-tx cap")
	}
	if amount > AvailablePoolLiquidity() {
		panic("insufficient native ugnot pool liquidity")
	}
	v := mustVault(vaultID)
	if v.Owner != cur.Previous().Address() {
		panic("unauthorized: caller is not vault owner")
	}
	if v.Liquidated {
		panic("vault is liquidated")
	}

	combinedDebt := v.DebtPrincipal + v.NativeDebtUgnot + amount
	cfg := tierConfigs[v.Tier]
	if (v.CollateralValue*10000)/combinedDebt < cfg.MinCRBps {
		panic("insufficient collateral ratio for combined IXC + ugnot debt")
	}

	v.NativeDebtUgnot += amount
	v.Mode = DebtModePool
	poolBorrowed += amount

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), v.Owner, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	chain.Emit("cdp_native_borrowed", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(amount, 10))
}

// RepayNativeUgnot repays native ugnot debt and restores pool liquidity.
func RepayNativeUgnot(cur realm, vaultID uint64, amount int64) {
	v := mustVault(vaultID)
	if v.Liquidated || v.NativeDebtUgnot == 0 {
		panic("no active native ugnot debt")
	}
	if amount <= 0 {
		panic("must send positive ugnot")
	}
	repay := amount
	if repay > v.NativeDebtUgnot {
		repay = v.NativeDebtUgnot
	}
	originBanker := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	if originBanker.GetCoin(cur.Address(), "ugnot") < repay {
		panic("insufficient ugnot attached for repayment")
	}
	originBanker.SendCoins(cur.Address(), cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", repay)))

	v.NativeDebtUgnot -= repay
	poolBorrowed -= repay
	chain.Emit("cdp_native_repaid", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(repay, 10))
}
