package treasury

import (
	"strconv"

	"gno.land/r/nym-pigeon999/rc1/coo/access"
)

// checkWithdrawal validates a withdrawal's recipient, amount and memo.
func checkWithdrawal(to address, amount int64, memo string) {
	if !to.IsValid() {
		fail(ErrInvalidArgument, "invalid recipient")
	}

	if !isLowercase(to.String()) {
		fail(ErrInvalidArgument, "recipient address must be lowercase")
	}

	if to == Address() {
		fail(ErrInvalidArgument, "the treasury cannot pay itself")
	}

	if amount <= 0 {
		fail(ErrInvalidArgument, "amount must be positive")
	}

	checkMemo(memo)
}

// assertManager fails unless caller holds RoleTreasuryManager in the access realm.
func assertManager(caller address) {
	if !access.HasRole(access.RoleTreasuryManager, caller) {
		fail(ErrUnauthorized, "treasury manager only")
	}
}

// checkMemo fails when memo is longer than maxMemoLen bytes.
func checkMemo(memo string) {
	if len(memo) > maxMemoLen {
		fail(ErrInvalidArgument, "memo is longer than "+strconv.Itoa(maxMemoLen)+" bytes")
	}
}
