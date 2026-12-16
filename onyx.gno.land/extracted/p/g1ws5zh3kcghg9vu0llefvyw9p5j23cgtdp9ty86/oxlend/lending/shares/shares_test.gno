package shares

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestMintSharesAtPar(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState() // ExchangeRate = Ray (1:1)

	shares, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("MintShares returned error: %v", err)
	}
	if shares != 1000*Ray {
		t.Fatalf("MintShares(1000 Ray) = %d shares, want %d", shares, 1000*Ray)
	}
	if led.BalanceOf(alice) != 1000*Ray {
		t.Fatalf("BalanceOf(alice) = %d, want %d", led.BalanceOf(alice), 1000*Ray)
	}
	if state.TotalShares != 1000*Ray {
		t.Fatalf("TotalShares = %d, want %d", state.TotalShares, 1000*Ray)
	}
	if state.TotalUnderlying != 1000*Ray {
		t.Fatalf("TotalUnderlying = %d, want %d", state.TotalUnderlying, 1000*Ray)
	}
}

func TestMintSharesAfterInterest(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState()

	// Deposit 1000 Ray underlying at par -> 1000 Ray shares
	_, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("initial MintShares: %v", err)
	}

	// Accrue 10% interest per block for 1 block
	// rateNano = 10% * NanoRay = 0.1 * 1e9 = 1e8
	AccrueInterest(&state, 100_000_000, 1)
	// ExchangeRate should now be Ray * 1.1 = 1.1e9
	if state.ExchangeRate != Ray+100_000_000 {
		t.Fatalf("ExchangeRate after accrual = %d, want %d", state.ExchangeRate, Ray+100_000_000)
	}

	// New deposit of 1000 Ray underlying should get fewer shares (exchange rate > 1)
	shares, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("second MintShares: %v", err)
	}
	// shares = 1000 * Ray / 1.1 ≈ 909090909
	if shares < 909*Ray || shares > 910*Ray {
		t.Fatalf("MintShares after interest = %d shares, want ~909-910 Ray", shares)
	}
}

func TestRedeemSharesAtPar(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState()

	// Mint 1000 Ray shares
	_, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("MintShares: %v", err)
	}

	// Redeem all shares -> should get 1000 Ray underlying back
	underlying, err := RedeemShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("RedeemShares returned error: %v", err)
	}
	if underlying != 1000*Ray {
		t.Fatalf("RedeemShares(1000 Ray) = %d underlying, want %d", underlying, 1000*Ray)
	}
	if led.BalanceOf(alice) != 0 {
		t.Fatalf("BalanceOf(alice) after redeem = %d, want 0", led.BalanceOf(alice))
	}
}

func TestRedeemSharesAfterInterest(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState()

	// Mint 1000 Ray shares at par
	_, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("MintShares: %v", err)
	}

	// Accrue 10% interest
	AccrueInterest(&state, 100_000_000, 1)

	// Redeem all shares -> should get more than 1000 Ray underlying
	underlying, err := RedeemShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("RedeemShares: %v", err)
	}
	// 1000 shares * 1.1 exchange rate = 1100 Ray underlying
	want := 1000 * state.ExchangeRate // = 1000 * 1.1e9 = 1.1e12
	if underlying != want {
		t.Fatalf("RedeemShares after interest = %d underlying, want %d", underlying, want)
	}
	if underlying <= 1000*Ray {
		t.Fatalf("RedeemShares after interest should yield more than principal, got %d", underlying)
	}
}

func TestInsufficientShares(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState()

	// Mint 100 shares
	_, err := MintShares(led, &state, alice, 100)
	if err != nil {
		t.Fatalf("MintShares: %v", err)
	}

	// Try to redeem 200 shares -> insufficient
	_, err = RedeemShares(led, &state, alice, 200)
	if err == nil {
		t.Fatalf("RedeemShares(200) should have failed with insufficient shares")
	}
}

func TestZeroAmounts(t *testing.T) {
	alice := testutils.TestAddress("alice")
	led := &ShareLedger{}
	state := NewMarketState()

	// Zero underlying -> error
	_, err := MintShares(led, &state, alice, 0)
	if err == nil {
		t.Fatalf("MintShares(0) should have failed")
	}

	// Negative underlying -> error
	_, err = MintShares(led, &state, alice, -100)
	if err == nil {
		t.Fatalf("MintShares(-100) should have failed")
	}

	// Zero shares -> error
	_, err = RedeemShares(led, &state, alice, 0)
	if err == nil {
		t.Fatalf("RedeemShares(0) should have failed")
	}
}

func TestMultipleDepositors(t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	led := &ShareLedger{}
	state := NewMarketState()

	// Alice deposits 1000 Ray
	_, err := MintShares(led, &state, alice, 1000*Ray)
	if err != nil {
		t.Fatalf("Alice MintShares: %v", err)
	}
	// Bob deposits 2000 Ray
	_, err = MintShares(led, &state, bob, 2000*Ray)
	if err != nil {
		t.Fatalf("Bob MintShares: %v", err)
	}

	if led.BalanceOf(alice) != 1000*Ray {
		t.Fatalf("Alice balance = %d, want %d", led.BalanceOf(alice), 1000*Ray)
	}
	if led.BalanceOf(bob) != 2000*Ray {
		t.Fatalf("Bob balance = %d, want %d", led.BalanceOf(bob), 2000*Ray)
	}
	if state.TotalShares != 3000*Ray {
		t.Fatalf("TotalShares = %d, want %d", state.TotalShares, 3000*Ray)
	}
	if state.TotalUnderlying != 3000*Ray {
		t.Fatalf("TotalUnderlying = %d, want %d", state.TotalUnderlying, 3000*Ray)
	}
}

func TestExchangeRateGrowth(t *testing.T) {
	state := NewMarketState()

	if state.ExchangeRate != Ray {
		t.Fatalf("Initial ExchangeRate = %d, want %d", state.ExchangeRate, Ray)
	}

	// Accrue interest multiple times
	AccrueInterest(&state, 50_000_000, 1) // 5% per block
	if state.ExchangeRate <= Ray {
		t.Fatalf("ExchangeRate should grow after accrual, got %d", state.ExchangeRate)
	}

	AccrueInterest(&state, 50_000_000, 1)
	secondRate := state.ExchangeRate
	AccrueInterest(&state, 50_000_000, 1)
	if state.ExchangeRate <= secondRate {
		t.Fatalf("ExchangeRate should continue growing, got %d <= %d", state.ExchangeRate, secondRate)
	}
}

func TestSharesForUnderlying(t *testing.T) {
	// At 1:1 exchange rate
	if got := SharesForUnderlying(100*Ray, Ray); got != 100*Ray {
		t.Fatalf("SharesForUnderlying(100 Ray, Ray) = %d, want %d", got, 100*Ray)
	}

	// At 2:1 exchange rate (each share worth 2 underlying)
	if got := SharesForUnderlying(200*Ray, 2*Ray); got != 100*Ray {
		t.Fatalf("SharesForUnderlying(200 Ray, 2 Ray) = %d, want %d", got, 100*Ray)
	}
}

func TestUnderlyingForShares(t *testing.T) {
	// At 1:1 exchange rate
	if got := UnderlyingForShares(100*Ray, Ray); got != 100*Ray {
		t.Fatalf("UnderlyingForShares(100 Ray, Ray) = %d, want %d", got, 100*Ray)
	}

	// At 2:1 exchange rate (each share worth 2 underlying)
	if got := UnderlyingForShares(100*Ray, 2*Ray); got != 200*Ray {
		t.Fatalf("UnderlyingForShares(100 Ray, 2 Ray) = %d, want %d", got, 200*Ray)
	}
}
