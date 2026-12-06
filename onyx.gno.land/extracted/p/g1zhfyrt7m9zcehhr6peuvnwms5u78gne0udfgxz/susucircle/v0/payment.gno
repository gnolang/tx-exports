package susucircle

import (
	"chain"
	"errors"
)

var (
	ErrNoPayment      = errors.New("susucircle: no coins were sent; attach the contribution with -send")
	ErrWrongDenom     = errors.New("susucircle: only ugnot is accepted")
	ErrWrongAmount    = errors.New("susucircle: send exactly the circle's contribution")
	ErrUnexpectedSend = errors.New("susucircle: this action does not take coins; send nothing")
)

// CheckPayment verifies that sent is exactly one coin of Denom worth
// exactly want. Underpaying would leave the pot short; overpaying would
// strand coins in the realm with no owner, so both are refused and the
// whole transaction (including the transfer) is reverted.
func CheckPayment(sent chain.Coins, want int64) error {
	if len(sent) == 0 {
		return ErrNoPayment
	}
	if len(sent) != 1 || sent[0].Denom != Denom {
		return ErrWrongDenom
	}
	if sent[0].Amount != want {
		return ErrWrongAmount
	}
	return nil
}

// CheckNoPayment is used by actions such as Join or Cancel. Coins sent to
// them would otherwise sit in the realm without being counted in any pot.
func CheckNoPayment(sent chain.Coins) error {
	if len(sent) != 0 {
		return ErrUnexpectedSend
	}
	return nil
}
