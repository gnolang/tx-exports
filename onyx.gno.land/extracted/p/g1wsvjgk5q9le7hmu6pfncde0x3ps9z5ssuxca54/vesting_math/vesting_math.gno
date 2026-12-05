// Vesting math is pure so it can be tested without a token import.
// A funded schedule is generated per token because Gno has no dynamic import.
// The generated realm must not give an administrator a withdrawal of vested funds.
package vesting_math

import "errors"

func Vested(total int64, start int64, cliff int64, duration int64, now int64) (int64, error) {
	if total < 0 || cliff < 0 || duration <= 0 || cliff > duration {
		return 0, errors.New("invalid schedule")
	}
	if now < start+cliff {
		return 0, nil
	}
	if now >= start+duration {
		return total, nil
	}
	elapsed := now - start
	if total > 0 && elapsed > 0 && total > (1<<63-1)/elapsed {
		return 0, errors.New("vesting multiplication would overflow")
	}
	return total * elapsed / duration, nil
}

func Claimable(total int64, claimed int64, start int64, cliff int64, duration int64, now int64) (int64, error) {
	vested, err := Vested(total, start, cliff, duration, now)
	if err != nil {
		return 0, err
	}
	if claimed < 0 || claimed > vested {
		return 0, errors.New("claimed amount is inconsistent")
	}
	return vested - claimed, nil
}
