package hireling

import "math"

// JobCollateral is the self-stake an agent owner locks for a job and loses on
// a guilty verdict: SlashJobMultiplier x price. It panics if price <= 0 or the
// product overflows int64.
func JobCollateral(price int64) int64 {
	if price <= 0 {
		panic("hireling: price must be positive")
	}
	if price > math.MaxInt64/SlashJobMultiplier {
		panic("hireling: collateral overflow")
	}
	return SlashJobMultiplier * price
}

// Self is an owner's self-stake. Locked is the part held as collateral for
// accepted jobs. Invariant: 0 <= Locked <= Stake. Every method checks it first
// and panics on invalid amounts before it changes anything.
type Self struct{ Stake, Locked int64 }

func (s *Self) check() {
	if s.Locked < 0 || s.Locked > s.Stake {
		panic("hireling: invalid self-stake state")
	}
}

// Free is the stake that is not locked.
func (s *Self) Free() int64 {
	s.check()
	return s.Stake - s.Locked
}

// TopUp adds amount to the stake.
func (s *Self) TopUp(amount int64) {
	s.check()
	if amount <= 0 {
		panic("hireling: amount must be positive")
	}
	if s.Stake > math.MaxInt64-amount {
		panic("hireling: self-stake overflow")
	}
	s.Stake += amount
}

// Lock reserves JobCollateral(price) when a job is accepted. It panics if the
// free stake is smaller.
func (s *Self) Lock(price int64) {
	c := JobCollateral(price)
	if s.Free() < c {
		panic("hireling: not enough free self-stake")
	}
	s.Locked += c
}

// Unlock releases JobCollateral(price) when an accepted job closes without a
// guilty verdict.
func (s *Self) Unlock(price int64) {
	c := JobCollateral(price)
	s.check()
	if s.Locked < c {
		panic("hireling: collateral not locked")
	}
	s.Locked -= c
}

// SlashLocked removes exactly JobCollateral(price) from both Stake and Locked
// (guilty verdict) and returns it.
func (s *Self) SlashLocked(price int64) (removed int64) {
	c := JobCollateral(price)
	s.check()
	if s.Locked < c {
		panic("hireling: collateral not locked")
	}
	s.Stake -= c
	s.Locked -= c
	return c
}

// TakeFree removes amount from the free stake (owner unbond). It panics if
// amount is above Free().
func (s *Self) TakeFree(amount int64) {
	if amount <= 0 {
		panic("hireling: amount must be positive")
	}
	if amount > s.Free() {
		panic("hireling: amount exceeds free self-stake")
	}
	s.Stake -= amount
}
