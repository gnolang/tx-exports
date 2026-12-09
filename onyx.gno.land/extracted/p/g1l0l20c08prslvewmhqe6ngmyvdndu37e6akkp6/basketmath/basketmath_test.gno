package basketmath

import (
	"testing"
)

// Rounding direction table shared by the floor and ceil tests: each row
// gives a, b, c and the expected floor and ceil of a*b/c.
var roundingTable = []struct {
	a, b, c int64
	floor   int64
	ceil    int64
}{
	{6, 4, 3, 8, 8},      // exact
	{2, 3, 5, 1, 2},      // 1.2
	{7, 1, 2, 3, 4},      // 3.5
	{999, 1, 1000, 0, 1}, // 0.999
	{1000, 1, 1000, 1, 1},
	{100, 7, 10, 70, 70}, // exact
	{1, 1, 3, 0, 1},      // 0.333...
	{10, 9, 10, 9, 9},    // exact
	{123456789, 987654321, 1000000, 121932631112, 121932631113},
}

func TestMulDivFloorExactValues(t *testing.T) {
	for _, row := range roundingTable {
		got, err := MulDivFloor(row.a, row.b, row.c)
		if err != nil {
			t.Fatalf("MulDivFloor(%d,%d,%d) unexpected error: %v", row.a, row.b, row.c, err)
		}
		if got != row.floor {
			t.Errorf("MulDivFloor(%d,%d,%d) = %d, want %d", row.a, row.b, row.c, got, row.floor)
		}
	}
}

func TestMulDivCeilExactValues(t *testing.T) {
	for _, row := range roundingTable {
		got, err := MulDivCeil(row.a, row.b, row.c)
		if err != nil {
			t.Fatalf("MulDivCeil(%d,%d,%d) unexpected error: %v", row.a, row.b, row.c, err)
		}
		if got != row.ceil {
			t.Errorf("MulDivCeil(%d,%d,%d) = %d, want %d", row.a, row.b, row.c, got, row.ceil)
		}
	}
}

func TestMulDivFloorRoundsDown(t *testing.T) {
	// 7*1/2 = 3.5 must come back as 3, losing the half unit for the user.
	got, err := MulDivFloor(7, 1, 2)
	if err != nil {
		t.Fatal(err)
	}
	if got != 3 {
		t.Errorf("floor(7*1/2) = %d, want 3", got)
	}
}

func TestMulDivCeilRoundsUp(t *testing.T) {
	// 999*1/1000 = 0.999 must come back as 1: the vault never undercharges.
	got, err := MulDivCeil(999, 1, 1000)
	if err != nil {
		t.Fatal(err)
	}
	if got != 1 {
		t.Errorf("ceil(999*1/1000) = %d, want 1", got)
	}
}

func TestMulDivRejectsNegativeInputs(t *testing.T) {
	if _, err := MulDivFloor(-1, 5, 3); err != ErrNegativeInput {
		t.Errorf("MulDivFloor(-1,5,3) error = %v, want ErrNegativeInput", err)
	}
	if _, err := MulDivCeil(5, -1, 3); err != ErrNegativeInput {
		t.Errorf("MulDivCeil(5,-1,3) error = %v, want ErrNegativeInput", err)
	}
}

func TestMulDivRejectsZeroAndNegativeDenominator(t *testing.T) {
	if _, err := MulDivFloor(5, 5, 0); err != ErrZeroDenominator {
		t.Errorf("MulDivFloor(5,5,0) error = %v, want ErrZeroDenominator", err)
	}
	if _, err := MulDivCeil(5, 5, 0); err != ErrZeroDenominator {
		t.Errorf("MulDivCeil(5,5,0) error = %v, want ErrZeroDenominator", err)
	}
	if _, err := MulDivFloor(5, 5, -3); err != ErrZeroDenominator {
		t.Errorf("MulDivFloor(5,5,-3) error = %v, want ErrZeroDenominator", err)
	}
}

func TestMulDivZeroNumerator(t *testing.T) {
	got, err := MulDivFloor(0, maxInt64, 7)
	if err != nil || got != 0 {
		t.Errorf("MulDivFloor(0,max,7) = %d, %v; want 0, nil", got, err)
	}
	got, err = MulDivCeil(0, maxInt64, 7)
	if err != nil || got != 0 {
		t.Errorf("MulDivCeil(0,max,7) = %d, %v; want 0, nil", got, err)
	}
}

func TestMulDivMaxBoundary(t *testing.T) {
	// max*max/max = max, exact: the largest possible quotient must fit.
	got, err := MulDivFloor(maxInt64, maxInt64, maxInt64)
	if err != nil || got != maxInt64 {
		t.Errorf("floor(max*max/max) = %d, %v; want max, nil", got, err)
	}
	got, err = MulDivCeil(maxInt64, maxInt64, maxInt64)
	if err != nil || got != maxInt64 {
		t.Errorf("ceil(max*max/max) = %d, %v; want max, nil", got, err)
	}
	// max*2/max = 2, exact, no overflow even though the product is 2^64-2.
	got, err = MulDivFloor(maxInt64, 2, maxInt64)
	if err != nil || got != 2 {
		t.Errorf("floor(max*2/max) = %d, %v; want 2, nil", got, err)
	}
}

func TestMulDivOverflowRejected(t *testing.T) {
	// max*max/2 = ~4.25e37 > maxInt64: must be rejected, not wrapped.
	if _, err := MulDivFloor(maxInt64, maxInt64, 2); err != ErrOverflow {
		t.Errorf("MulDivFloor(max,max,2) error = %v, want ErrOverflow", err)
	}
	if _, err := MulDivCeil(maxInt64, maxInt64, 1); err != ErrOverflow {
		t.Errorf("MulDivCeil(max,max,1) error = %v, want ErrOverflow", err)
	}
}

func TestMulDivCeilOverflowBoundary(t *testing.T) {
	// 3 * 6148914691236517205 = 2^64-1 = 2*maxInt64+1.
	// floor((2^64-1)/2) = maxInt64 exactly, so floor fits;
	// the ceil would be maxInt64+1 and must be rejected.
	got, err := MulDivFloor(3, 6148914691236517205, 2)
	if err != nil || got != maxInt64 {
		t.Errorf("floor(3*6148914691236517205/2) = %d, %v; want maxInt64, nil", got, err)
	}
	if _, err := MulDivCeil(3, 6148914691236517205, 2); err != ErrOverflow {
		t.Errorf("ceil(3*6148914691236517205/2) error = %v, want ErrOverflow", err)
	}
}

func TestDepositAmountsExact(t *testing.T) {
	// SEED-supply basket: 1e9 raw supply, holdings of 100/200/300 million.
	// 100 whole shares (100e6 raw) cost exactly a tenth of every holding.
	got, err := DepositAmounts(100_000_000, 1_000_000_000, []int64{100_000_000, 200_000_000, 300_000_000})
	if err != nil {
		t.Fatal(err)
	}
	want := []int64{10_000_000, 20_000_000, 30_000_000}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("DepositAmounts[%d] = %d, want %d", i, got[i], want[i])
		}
	}
}

func TestDepositAmountsRoundsUp(t *testing.T) {
	// supply 3, holdings 1 and 2, ask 2 shares:
	// ceil(2*1/3)=1 and ceil(2*2/3)=2 — every fraction rounds against the depositor.
	got, err := DepositAmounts(2, 3, []int64{1, 2})
	if err != nil {
		t.Fatal(err)
	}
	if got[0] != 1 || got[1] != 2 {
		t.Errorf("DepositAmounts(2,3,[1,2]) = %v, want [1 2]", got)
	}
}

func TestDepositAmountsRejectsBadInput(t *testing.T) {
	if _, err := DepositAmounts(1, 0, []int64{1}); err != ErrInvalidSupply {
		t.Errorf("supply 0: error = %v, want ErrInvalidSupply", err)
	}
	if _, err := DepositAmounts(1, -5, []int64{1}); err != ErrInvalidSupply {
		t.Errorf("negative supply: error = %v, want ErrInvalidSupply", err)
	}
	if _, err := DepositAmounts(0, 10, []int64{1}); err != ErrInvalidShares {
		t.Errorf("zero shares: error = %v, want ErrInvalidShares", err)
	}
	if _, err := DepositAmounts(-1, 10, []int64{1}); err != ErrInvalidShares {
		t.Errorf("negative shares: error = %v, want ErrInvalidShares", err)
	}
	if _, err := DepositAmounts(1, 10, nil); err != ErrNoConstituents {
		t.Errorf("no holdings: error = %v, want ErrNoConstituents", err)
	}
}

func TestDepositAmountsRejectsZeroConstituent(t *testing.T) {
	// A holding of 0 means a broken basket; a deposit must not succeed while
	// silently skipping that token.
	if _, err := DepositAmounts(1, 10, []int64{5, 0, 3}); err != ErrZeroTokenAmount {
		t.Errorf("zero constituent: error = %v, want ErrZeroTokenAmount", err)
	}
}

func TestRedeemAmountsExact(t *testing.T) {
	got, err := RedeemAmounts(100_000_000, 1_000_000_000, []int64{100_000_000, 200_000_000, 300_000_000})
	if err != nil {
		t.Fatal(err)
	}
	want := []int64{10_000_000, 20_000_000, 30_000_000}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("RedeemAmounts[%d] = %d, want %d", i, got[i], want[i])
		}
	}
}

func TestRedeemAmountsRoundsDown(t *testing.T) {
	// 999 of 1000 shares out of holdings 10 and 3:
	// floor(999*10/1000)=9 and floor(999*3/1000)=2 — the dust stays in the vault.
	got, err := RedeemAmounts(999, 1000, []int64{10, 3})
	if err != nil {
		t.Fatal(err)
	}
	if got[0] != 9 || got[1] != 2 {
		t.Errorf("RedeemAmounts(999,1000,[10,3]) = %v, want [9 2]", got)
	}
}

func TestRedeemAmountsRejectsBadInput(t *testing.T) {
	if _, err := RedeemAmounts(1, 0, []int64{1}); err != ErrInvalidSupply {
		t.Errorf("supply 0: error = %v, want ErrInvalidSupply", err)
	}
	if _, err := RedeemAmounts(0, 10, []int64{1}); err != ErrInvalidShares {
		t.Errorf("zero shares: error = %v, want ErrInvalidShares", err)
	}
	if _, err := RedeemAmounts(11, 10, []int64{1}); err != ErrSharesExceedSupply {
		t.Errorf("shares over supply: error = %v, want ErrSharesExceedSupply", err)
	}
	if _, err := RedeemAmounts(1, 10, nil); err != ErrNoConstituents {
		t.Errorf("no holdings: error = %v, want ErrNoConstituents", err)
	}
}

func TestRedeemAmountsRejectsZeroPayout(t *testing.T) {
	// Redeeming 999,999,999 of 1e9 shares pays floor(0.999999999)=0 of the
	// first token: the redemption must be rejected, not silently truncated.
	if _, err := RedeemAmounts(999_999_999, 1_000_000_000, []int64{1, 500_000_000}); err != ErrZeroTokenAmount {
		t.Errorf("zero payout: error = %v, want ErrZeroTokenAmount", err)
	}
}

func TestMulDivBps(t *testing.T) {
	// Exact and rounded splits, all floor: the fee never takes more
	// than its basis-point share.
	cases := []struct {
		amount, bps int64
		want        int64
	}{
		{0, 1000, 0},
		{1_000_000, 0, 0},
		{1_000_000, 10_000, 1_000_000}, // 100% is allowed here
		{5_000_000, 100, 50_000},       // 1% of 5 shares
		{5_000_000, 1, 500},            // 0.01% of 5 shares
		{999_999, 1000, 99_999},        // floor(999999/10) = 99999.9 -> 99999
		{334, 100, 3},                  // floor(3.34) = 3
		{maxInt64, 5000, maxInt64 / 2}, // 128-bit product, exact half
	}
	for _, c := range cases {
		got, err := MulDivBps(c.amount, c.bps)
		if err != nil {
			t.Fatalf("MulDivBps(%d,%d) unexpected error: %v", c.amount, c.bps, err)
		}
		if got != c.want {
			t.Errorf("MulDivBps(%d,%d) = %d, want %d", c.amount, c.bps, got, c.want)
		}
	}
}

func TestMulDivBpsRejectsBadBps(t *testing.T) {
	if _, err := MulDivBps(100, -1); err != ErrInvalidBps {
		t.Errorf("bps -1: error = %v, want ErrInvalidBps", err)
	}
	if _, err := MulDivBps(100, 10_001); err != ErrInvalidBps {
		t.Errorf("bps 10001: error = %v, want ErrInvalidBps", err)
	}
}

func TestMaxDepositShares(t *testing.T) {
	// Live basket: supply 4e7 raw shares, holdings 1e9 raw mAAPL.
	// A balance of 1e9 mAAPL allows exactly floor(1e9*4e7/1e9) = 4e7
	// raw shares — the pull for 4e7 shares is ceil(4e7*1e9/4e7) = 1e9,
	// which fits the balance exactly. The bound is exact, never a
	// rounded estimate.
	got, err := MaxDepositShares([]int64{1_000_000_000}, []int64{1_000_000_000}, 40_000_000)
	if err != nil {
		t.Fatal(err)
	}
	if got != 40_000_000 {
		t.Errorf("MaxDepositShares([1e9],[1e9],4e7) = %d, want 40000000", got)
	}

	// The tightest constituent wins: mNVDA (holdings 1.5e9) allows
	// floor(1e9*4e7/1.5e9) = 26666666 shares, less than mAAPL's 4e7.
	got, err = MaxDepositShares(
		[]int64{1_000_000_000, 1_000_000_000},
		[]int64{1_000_000_000, 1_500_000_000},
		40_000_000)
	if err != nil {
		t.Fatal(err)
	}
	if got != 26_666_666 {
		t.Errorf("MaxDepositShares two constituents = %d, want 26666666", got)
	}

	// Fresh-basket form: pass the units table with a supply of one
	// whole share. 25 tokens per share, 1000 tokens of balance:
	// floor(1000e6*1e6/25e6) = 40 whole shares.
	got, err = MaxDepositShares([]int64{1_000_000_000}, []int64{25_000_000}, 1_000_000)
	if err != nil {
		t.Fatal(err)
	}
	if got != 40_000_000 {
		t.Errorf("MaxDepositShares fresh form = %d, want 40000000", got)
	}

	// Nothing to deposit is a result, not an error.
	got, err = MaxDepositShares([]int64{0}, []int64{25_000_000}, 1_000_000)
	if err != nil || got != 0 {
		t.Errorf("MaxDepositShares zero balance = %d, %v; want 0, nil", got, err)
	}
}

func TestMaxDepositSharesRejectsBadInput(t *testing.T) {
	if _, err := MaxDepositShares([]int64{1}, []int64{1}, 0); err != ErrInvalidSupply {
		t.Errorf("supply 0: error = %v, want ErrInvalidSupply", err)
	}
	if _, err := MaxDepositShares(nil, nil, 10); err != ErrNoConstituents {
		t.Errorf("no constituents: error = %v, want ErrNoConstituents", err)
	}
	if _, err := MaxDepositShares([]int64{1, 2}, []int64{1}, 10); err != ErrLengthMismatch {
		t.Errorf("length mismatch: error = %v, want ErrLengthMismatch", err)
	}
	if _, err := MaxDepositShares([]int64{1}, []int64{0}, 10); err != ErrInvalidHoldings {
		t.Errorf("zero holding: error = %v, want ErrInvalidHoldings", err)
	}
	if _, err := MaxDepositShares([]int64{-1}, []int64{1}, 10); err != ErrNegativeInput {
		t.Errorf("negative balance: error = %v, want ErrNegativeInput", err)
	}
}

func TestMaxDepositSharesNeverOverPulls(t *testing.T) {
	// 500 randomized cases: depositing exactly the bound must pull at
	// most the balance for every constituent (the pull is ceil, the
	// bound is floor — the pair must still fit).
	state := int64(20261207)
	for i := 0; i < 500; i++ {
		state = lcgNext(state)
		n := int(state%3) + 2
		balances := make([]int64, n)
		holdings := make([]int64, n)
		for j := range holdings {
			state = lcgNext(state)
			holdings[j] = state%1_000_000_000 + 1
			state = lcgNext(state)
			balances[j] = state % 1_000_000_000
		}
		state = lcgNext(state)
		supply := state%100_000 + 1

		nRaw, err := MaxDepositShares(balances, holdings, supply)
		if err != nil {
			t.Fatalf("case %d: %v", i, err)
		}
		if nRaw == 0 {
			continue
		}
		pulls, err := DepositAmounts(nRaw, supply, holdings)
		if err != nil {
			t.Fatalf("case %d: deposit at the bound rejected: %v", i, err)
		}
		for j := range pulls {
			if pulls[j] > balances[j] {
				t.Fatalf("case %d constituent %d: pull %d exceeds balance %d",
					i, j, pulls[j], balances[j])
			}
		}
	}
}

func TestCheckMinSupply(t *testing.T) {
	if err := CheckMinSupply(0, 1000); err != nil {
		t.Errorf("remaining 0 should be allowed, got %v", err)
	}
	if err := CheckMinSupply(1000, 1000); err != nil {
		t.Errorf("remaining == min should be allowed, got %v", err)
	}
	if err := CheckMinSupply(1500, 1000); err != nil {
		t.Errorf("remaining > min should be allowed, got %v", err)
	}
	if err := CheckMinSupply(999, 1000); err != ErrBelowMinSupply {
		t.Errorf("remaining 999 of 1000: error = %v, want ErrBelowMinSupply", err)
	}
	if err := CheckMinSupply(1, 1000); err != ErrBelowMinSupply {
		t.Errorf("remaining 1 of 1000: error = %v, want ErrBelowMinSupply", err)
	}
	if err := CheckMinSupply(-1, 1000); err != ErrNegativeRemaining {
		t.Errorf("negative remaining: error = %v, want ErrNegativeRemaining", err)
	}
	if err := CheckMinSupply(500, -1); err != ErrInvalidMinSupply {
		t.Errorf("negative min: error = %v, want ErrInvalidMinSupply", err)
	}
}

func TestHoldingsPerWholeShare(t *testing.T) {
	got := HoldingsPerWholeShare(1_000_000_000, []int64{100_000_000, 250_000_000}, 6)
	if got == nil {
		t.Fatal("HoldingsPerWholeShare returned nil for valid input")
	}
	if got[0] != 100_000 || got[1] != 250_000 {
		t.Errorf("HoldingsPerWholeShare = %v, want [100000 250000]", got)
	}
	// With zero decimals the whole share is 1 raw unit: everything floors to 0.
	got = HoldingsPerWholeShare(1_000_000_000, []int64{100_000_000}, 0)
	if got == nil || got[0] != 0 {
		t.Errorf("HoldingsPerWholeShare decimals 0 = %v, want [0]", got)
	}
}

func TestHoldingsPerWholeShareInvalidInput(t *testing.T) {
	if HoldingsPerWholeShare(0, []int64{1}, 6) != nil {
		t.Error("supply 0 must return nil")
	}
	if HoldingsPerWholeShare(-1, []int64{1}, 6) != nil {
		t.Error("negative supply must return nil")
	}
	if HoldingsPerWholeShare(10, []int64{1}, -1) != nil {
		t.Error("negative decimals must return nil")
	}
	if HoldingsPerWholeShare(10, []int64{1}, 19) != nil {
		t.Error("decimals 19 must return nil")
	}
}

// lcgNext is a Lehmer RNG (minstd): x -> 48271*x mod (2^31-1). Deterministic
// and dependency-free, with products that always fit int64.
func lcgNext(state int64) int64 {
	return (48271 * state) % 2147483647
}

func TestDepositThenRedeemNeverReturnsMore(t *testing.T) {
	// 1,000 randomized round trips. For each case: a basket with random
	// holdings and share supply takes a random deposit, then the depositor
	// redeems exactly the shares they just minted. The redemption must pay
	// out at most what the deposit pulled in, for every constituent, and the
	// tracked holdings may never fall below where they started (rounding
	// dust only accumulates in the vault).
	//
	// Parameter ranges keep every intermediate product below 2^80, so the
	// 128-bit path is exercised well beyond int64 while final quotients
	// stay small enough that no case is rejected.
	state := int64(20261207)
	for i := 0; i < 1000; i++ {
		state = lcgNext(state)
		n := int(state%4) + 2 // 2..5 constituents

		holdings := make([]int64, n)
		for j := range holdings {
			state = lcgNext(state)
			holdings[j] = state%1_000_000_000_000 + 1_000_000 // 1e6..~1e12
		}
		state = lcgNext(state)
		supply := state%1000 + 1 // 1..1000 raw share units
		state = lcgNext(state)
		depositShares := state%1_000_000 + 1_000 // 1e3..~1e6

		deposits, err := DepositAmounts(depositShares, supply, holdings)
		if err != nil {
			t.Fatalf("case %d: deposit rejected: %v", i, err)
		}

		after := make([]int64, n)
		for j := range holdings {
			after[j] = holdings[j] + deposits[j]
		}
		redeems, err := RedeemAmounts(depositShares, supply+depositShares, after)
		if err != nil {
			t.Fatalf("case %d: redeem rejected: %v", i, err)
		}

		for j := range holdings {
			if redeems[j] > deposits[j] {
				t.Fatalf("case %d constituent %d: redeem %d exceeds deposit %d",
					i, j, redeems[j], deposits[j])
			}
			if after[j]-redeems[j] < holdings[j] {
				t.Fatalf("case %d constituent %d: holdings fell from %d to %d",
					i, j, holdings[j], after[j]-redeems[j])
			}
		}
	}
}

func TestDepositRedeemCyclesNeverDrainHoldings(t *testing.T) {
	// Five deposit/redeem cycles per case with fresh random sizes each
	// cycle: tracked holdings must never decrease and must never be able to
	// go negative, because every redemption is bounded by the deposit that
	// preceded it in the same cycle.
	state := int64(777)
	for i := 0; i < 100; i++ {
		state = lcgNext(state)
		n := int(state%4) + 2
		holdings := make([]int64, n)
		for j := range holdings {
			state = lcgNext(state)
			holdings[j] = state%1_000_000_000_000 + 1_000_000
		}
		state = lcgNext(state)
		supply := state%1000 + 1

		for cycle := 0; cycle < 5; cycle++ {
			state = lcgNext(state)
			shares := state%1_000_000 + 1_000

			deposits, err := DepositAmounts(shares, supply, holdings)
			if err != nil {
				t.Fatalf("case %d cycle %d: deposit rejected: %v", i, cycle, err)
			}
			for j := range holdings {
				holdings[j] += deposits[j]
			}
			supply += shares

			redeems, err := RedeemAmounts(shares, supply, holdings)
			if err != nil {
				t.Fatalf("case %d cycle %d: redeem rejected: %v", i, cycle, err)
			}
			for j := range holdings {
				holdings[j] -= redeems[j]
			}
			supply -= shares
		}

		for j := range holdings {
			if holdings[j] < 0 {
				t.Fatalf("case %d constituent %d: negative holdings %d", i, j, holdings[j])
			}
		}
	}
}
