package treasury

import (
	"chain"
	"math"

	"gno.land/p/nym-pigeon999/rc0/access/v0"
)

// attachedAmount totals the ugnot in coins.
// It fails on any other denom, a negative amount, an overflowing total or a zero total.
func attachedAmount(coins chain.Coins) int64 {
	var amount int64

	for _, coin := range coins {
		if coin.Amount == 0 {
			continue
		}

		if coin.Denom != Denom || coin.Amount < 0 {
			fail(ErrInvalidArgument, "only "+Denom+" can be attached")
		}

		if coin.Amount > math.MaxInt64-amount {
			fail(ErrInvalidArgument, "attached amount overflows")
		}

		amount += coin.Amount
	}

	if amount == 0 {
		fail(ErrInvalidArgument, "attach "+Denom+" to a direct MsgCall")
	}

	return amount
}

// isLowercase reports whether text has no uppercase ASCII letters.
// An all-caps bech32 address is valid and names the same account,
// but GRC20 ledgers key balances by the address string:
// tokens sent to it would be out of the account's reach.
func isLowercase(text string) bool {
	for index := 0; index < len(text); index++ {
		if text[index] >= 'A' && text[index] <= 'Z' {
			return false
		}
	}

	return true
}

// Error codes.
// Panics read "treasury: <code>: <detail>".
const (
	ErrUnauthorized    = access.ErrUnauthorized
	ErrInvalidArgument = access.ErrInvalidArgument
	ErrNotFound        = access.ErrNotFound
	ErrInsufficient    = "insufficient_balance"
)

// Address is the treasury's address: send ugnot or GRC20 tokens here.
func Address() address {
	return self
}

// fail panics with a coded message: "treasury: <code>: <detail>".
func fail(code, detail string) {
	panic("treasury: " + code + ": " + detail)
}

// hasCoins reports whether coins holds a non-zero amount.
func hasCoins(coins chain.Coins) bool {
	for _, coin := range coins {
		if coin.Amount != 0 {
			return true
		}
	}

	return false
}
