package lendmath

import "testing"

// Share-math tests. Expected values are hand-computed from
// shares = floor(amount*totalShares/totalSupplied) and
// amount = floor(shares*totalSupplied/totalShares), arithmetic shown.

// ---- SharesForDeposit -------------------------------------------------------

func TestSharesForDeposit(t *testing.T) {
	cases := []struct {
		name      string
		amount    int64
		shares    int64
		supplied  int64
		want      int64
	}{
		// Genesis: the O26 seed. 1,000 WUSD in, 1e9 shares out, 1:1. This
		// branch runs exactly once in the life of the pool, at deploy, for
		// the protocol itself.
		{"genesis seed", 1000000000, 0, 0, 1000000000},
		{"genesis one unit", 1, 0, 0, 1},
		// Share price 1.1 (interest grew supplied to 1.1e9 behind 1e9
		// shares): 5.5e8 * 1e9 / 1.1e9 = 5.5e17/1.1e9 = 500,000,000.
		{"at price 1.1", 550000000, 1000000000, 1100000000, 500000000},
		// Floors: 9 * 3 / 10 = 27/10 = 2.7 -> 2.
		{"floor rounding", 9, 3, 10, 2},
		// Dust at a high price: 1 * 1e9 / 1.1e9 = 0.909 -> 0 shares. The
		// deposit buys nothing; the realm must refuse zero-share mints
		// (deposit stays the user's, no silent confiscation) - noted here
		// because the M7.3 realm test list depends on it.
		{"dust buys zero shares", 1, 1000000000, 1100000000, 0},
		{"max amount at par", MaxAmountMicro, 1000000000, 1000000000, MaxAmountMicro},
	}
	for _, c := range cases {
		if got := SharesForDeposit(c.amount, c.shares, c.supplied); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "zero amount", func() { SharesForDeposit(0, 0, 0) })
	mustPanic(t, "negative amount", func() { SharesForDeposit(-1, 0, 0) })
	mustPanic(t, "amount over cap", func() { SharesForDeposit(MaxAmountMicro+1, 0, 0) })
	mustPanic(t, "supplied without shares", func() { SharesForDeposit(1000000000, 0, 5) })
	mustPanic(t, "shares without supplied", func() { SharesForDeposit(1000000000, 5, 0) })
	mustPanic(t, "shares over cap", func() { SharesForDeposit(1000, MaxPoolTotalMicro+1, 1000) })
	mustPanic(t, "supplied over cap", func() { SharesForDeposit(1000, 1000, MaxPoolTotalMicro+1) })
}

// ---- AmountForWithdraw --------------------------------------------------------
//
// Worked examples:
//
//	full exit:      1e9 * 1.1e9 / 1e9 = 1.1e9 exactly (no floor loss)
//	half the shares: 5e8 * 1.1e9 / 1e9 = 5.5e17/1e9 = 550,000,000
//	floor:           1 * 10 / 3 = 3.33 -> 3

func TestAmountForWithdraw(t *testing.T) {
	cases := []struct {
		name     string
		shares   int64
		total    int64
		supplied int64
		want     int64
	}{
		{"zero shares", 0, 1000000000, 1100000000, 0},
		{"full exit is exact", 1000000000, 1000000000, 1100000000, 1100000000},
		{"half the shares at price 1.1", 500000000, 1000000000, 1100000000, 550000000},
		{"floor rounding", 1, 3, 10, 3},
		{"seed exits at par (no interest yet)", 1000000000, 1000000000, 1000000000, 1000000000},
		{"dust share of big pool", 1, 1000000000, 1100000000, 1}, // 1.1 -> 1
	}
	for _, c := range cases {
		if got := AmountForWithdraw(c.shares, c.total, c.supplied); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}

	mustPanic(t, "empty pool", func() { AmountForWithdraw(1, 0, 0) })
	mustPanic(t, "more shares than exist", func() { AmountForWithdraw(1001, 1000, 1000) })
	mustPanic(t, "negative shares", func() { AmountForWithdraw(-1, 1000, 1000) })
	mustPanic(t, "totals over cap", func() { AmountForWithdraw(1, MaxPoolTotalMicro+1, 1000) })
}

// Full-exit exactness as a sweep: redeeming ALL shares returns ALL supplied
// WUSD, to the unit, for every legal pool shape. (shares == totalShares
// makes totalShares*totalSupplied divide by totalShares evenly.)
func TestFullExitIsExact(t *testing.T) {
	totals := []int64{1, 2, 3, 999999, 1000000000, 1999999999, MaxPoolTotalMicro}
	supplieds := []int64{1, 3, 1000000000, 1100000000, MaxPoolTotalMicro}
	for _, ts := range totals {
		for _, sup := range supplieds {
			if got := AmountForWithdraw(ts, ts, sup); got != sup {
				t.Fatalf("ts=%d sup=%d: full exit returned %d", ts, sup, got)
			}
		}
	}
}

// Deposit-then-withdraw at unchanged totals can never pay out more than went
// in: both floors point the same way, into the pool. (Interest between the
// two calls can make a withdrawal exceed its deposit - that is the product -
// but the share math alone must never mint value.)
//
// The sweep only uses pool shapes with totalShares <= totalSupplied: that
// invariant holds in the real pool (price opens at 1.0 with the seed and
// only rises, because mints floor), and without it the sweep would price
// off broken states the bank can never reach. It also pins the invariant's
// preservation: shares <= supplied before a deposit implies the same after.
func TestRoundTripNeverPaysMore(t *testing.T) {
	pools := [][2]int64{ // {totalShares, totalSupplied}, shares <= supplied
		{1, 1},
		{3, 10},
		{999999, 1000000},
		{1000000000, 1000000000},
		{1000000000, 1100000000},
	}
	amounts := []int64{1, 2, 999999, 1000000, 123456789, MaxAmountMicro}
	for _, pool := range pools {
		ts, sup := pool[0], pool[1]
		for _, a := range amounts {
			if sup+a > MaxPoolTotalMicro {
				continue // the realm refuses deposits that break the pool cap
			}
			sh := SharesForDeposit(a, ts, sup)
			newTS, newSup := ts+sh, sup+a
			if newTS > newSup {
				t.Fatalf("ts=%d sup=%d a=%d: shares %d now exceed supplied %d",
					ts, sup, a, newTS, newSup)
			}
			out := AmountForWithdraw(sh, newTS, newSup)
			if out > a {
				t.Fatalf("ts=%d sup=%d a=%d: withdrew %d > deposited", ts, sup, a, out)
			}
		}
	}
}

// ---- the rounding attack, at the math level ----------------------------------
//
// TestRoundingAttackMotivation documents WHY O26 exists, in executable form.
// All numbers are hand-computed and stay inside MaxPoolTotalMicro (2e9),
// because a real pool can never exceed it either.
//
// WITHOUT a seed: the attacker is the first depositor with 1 unit (1 share),
// then donates 999,999 units straight to the pool totals (supplied 1e6,
// shares still 1). The victim deposits 999,999:
//
//	shares = floor(999,999 * 1 / 1,000,000) = 0   <- floored to nothing
//
// The victim owns zero shares; their deposit is pool property. The attacker
// redeems their single share: floor(1 * 1,999,999 / 1) = 1,999,999 - they
// walk out with the victim's money plus their own donation back.
//
// WITH the O26 seed: the genesis mint belongs to the protocol (1e9 shares
// against 1e9 supplied, locked forever). The same style of attack - donate
// 4e8 to spike the price, then let a victim deposit 6e8 - plays out as:
//
//	seed claim after donation: floor(1e9 * 1.4e9 / 1e9) = 1,400,000,000
//	  (the donation is absorbed by the LOCKED seed claim: pure loss for
//	  the attacker, which is the point of locking it)
//	victim shares: floor(6e8 * 1e9 / 1.4e9) = 428,571,428 (not zero)
//	  totals become shares 1,428,571,428, supplied 2e9
//	victim exit:  floor(428,571,428 * 2e9 / 1,428,571,428) = 599,999,999
//	seed claim:   floor(1e9 * 2e9 / 1,428,571,428)         = 1,400,000,000
//	  (1,428,571,428 * 1.4e9 = 1,999,999,999.2e9 < 2e18 <
//	   1,428,571,428 * 1,400,000,001)
//
// The victim keeps their 6e8 minus ONE rounding unit; claims sum to
// 1,999,999,999 <= the 2e9 pool. The attack dies on the seed's share mass.
// The realm-side proof (seed locked, no admin withdraw) is an M7.3
// exit-criteria test; this pins the arithmetic that realm relies on.
func TestRoundingAttackMotivation(t *testing.T) {
	// -- unseeded pool: the attack works --
	attackerShares := SharesForDeposit(1, 0, 0) // 1 share for 1 unit
	if attackerShares != 1 {
		t.Fatalf("attacker genesis: got %d shares, want 1", attackerShares)
	}
	const donation = int64(999999)
	ts, sup := attackerShares, 1+donation // shares 1, supplied 1e6
	const victimAmt = int64(999999)
	victimShares := SharesForDeposit(victimAmt, ts, sup)
	if victimShares != 0 {
		t.Fatalf("unseeded: victim got %d shares, expected 0 (attack premise changed)", victimShares)
	}
	attackerOut := AmountForWithdraw(attackerShares, ts, sup+victimAmt)
	if attackerOut != donation+victimAmt+1 {
		t.Fatalf("unseeded: attacker exited with %d, expected %d", attackerOut, donation+victimAmt+1)
	}

	// -- seeded pool (O26): the same attack fails --
	seedShares := SharesForDeposit(seed1kusd, 0, 0) // 1e9 shares, protocol's
	if seedShares != seed1kusd {
		t.Fatalf("seed mint: got %d, want 1e9", seedShares)
	}
	const seedDonation = int64(400000000)
	ts2, sup2 := seedShares, seed1kusd+seedDonation // 1e9 shares, 1.4e9 supplied

	// The donation only inflates the locked seed's claim: 1.4e9 exactly.
	if claim := AmountForWithdraw(seedShares, ts2, sup2); claim != 1400000000 {
		t.Fatalf("seeded: donation-phase seed claim %d, want 1.4e9", claim)
	}

	const victimAmt2 = int64(600000000)
	victimShares2 := SharesForDeposit(victimAmt2, ts2, sup2)
	if victimShares2 != 428571428 {
		t.Fatalf("seeded: victim got %d shares, want 428,571,428", victimShares2)
	}
	ts3, sup3 := ts2+victimShares2, sup2+victimAmt2 // 1,428,571,428 shares; 2e9 supplied
	victimOut := AmountForWithdraw(victimShares2, ts3, sup3)
	if victimOut != 599999999 {
		t.Fatalf("seeded: victim exited with %d, want 599,999,999 (one floor unit)", victimOut)
	}
	seedClaim := AmountForWithdraw(seedShares, ts3, sup3)
	if seedClaim != 1400000000 {
		t.Fatalf("seeded: seed claim %d, want 1.4e9", seedClaim)
	}
	if victimOut+seedClaim > sup3 {
		t.Fatalf("seeded: claims %d exceed pool %d", victimOut+seedClaim, sup3)
	}
}
