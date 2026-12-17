package hocku_credit_demo

import "chain"

const (
	nativeDenom = "ugnot"
	maxAmount   = 1<<63 - 1
	fullRate    = 10_000
)

func positiveAmount(amount int64) int64 {
	if amount <= 0 {
		panic("invalid_amount")
	}
	return amount
}

func addAmount(a, b int64) int64 {
	if a < 0 || b < 0 {
		panic("invalid_amount")
	}
	if b > maxAmount-a {
		panic("amount_overflow")
	}
	return a + b
}

func subtractAmount(balance, amount int64, insufficient string) int64 {
	if balance < 0 || amount < 0 {
		panic("invalid_amount")
	}
	if amount > balance {
		panic(insufficient)
	}
	return balance - amount
}

func requireExactNative(coins chain.Coins, expected int64) {
	positiveAmount(expected)
	if len(coins) != 1 {
		panic("invalid_coin_count")
	}
	if coins[0].Denom != nativeDenom {
		panic("wrong_denomination")
	}
	if coins[0].Amount != expected {
		panic("amount_mismatch")
	}
}

func splitAmount(amount, reserveBps int64) (reserve, spendable int64) {
	positiveAmount(amount)
	if reserveBps < 0 || reserveBps > fullRate {
		panic("invalid_reserve_rate")
	}
	// Multiplying the full amount by the rate could overflow. Divide first,
	// then floor only the bounded remainder term. The two terms sum to ≤ amount.
	reserve = (amount/fullRate)*reserveBps + (amount%fullRate)*reserveBps/fullRate
	return reserve, amount - reserve
}
