package treasury

import (
	"chain"
	"strconv"
)

// Event types.
const (
	EventDeposited = "Deposited"
	EventWithdrawn = "Withdrawn"
)

func emitDeposited(caller address, amount int64, memo string) {
	chain.Emit(EventDeposited, "from", caller.String(), "asset", Denom, "amount", strconv.FormatInt(amount, 10),
		"memo", memo)
}

func emitWithdrawn(asset string, to address, amount int64, caller address, memo string) {
	chain.Emit(EventWithdrawn, "asset", asset, "to", to.String(), "amount", strconv.FormatInt(amount, 10),
		"by", caller.String(), "memo", memo)
}
