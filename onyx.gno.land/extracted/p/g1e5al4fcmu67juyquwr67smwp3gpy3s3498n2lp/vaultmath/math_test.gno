package vaultmath

import "testing"

func TestEmptyVaultAndInitialNAV(t *testing.T) {
	if got := NAVPerShare(0, 0); got != InitialNAVPerShare {
		t.Fatalf("expected InitialNAVPerShare=%d, got %d", InitialNAVPerShare, got)
	}
	if got := PreviewDeposit(0, 0, 0); got != 0 {
		t.Fatalf("expected 0 shares for 0 deposit, got %d", got)
	}
	if got := PreviewRedeem(0, 1_000_000, 1_000_000_000); got != 0 {
		t.Fatalf("expected 0 assets for 0 redeem, got %d", got)
	}

	// First deposit of 1_000_000 ugnot (1 GNOT) mints 1_000_000_000 shares
	shares := PreviewDeposit(1_000_000, 0, 0)
	if shares != 1_000_000_000 {
		t.Fatalf("expected 1_000_000_000 shares, got %d", shares)
	}
	if nav := NAVPerShare(1_000_000, shares); nav != InitialNAVPerShare {
		t.Fatalf("expected NAVPerShare=%d after initial deposit, got %d", InitialNAVPerShare, nav)
	}
}

func TestRoundingFavorsVault(t *testing.T) {
	totalAssets := int64(1_000_003)
	totalShares := int64(1_000_000_000)

	// Deposit -> Redeem round-trip must never yield more assets than deposited.
	depositAmt := int64(333_333)
	minted := PreviewDeposit(depositAmt, totalAssets, totalShares)
	redeemed := PreviewRedeem(minted, totalAssets+depositAmt, totalShares+minted)
	if redeemed > depositAmt {
		t.Fatalf("round-trip leakage: deposited %d, redeemed %d", depositAmt, redeemed)
	}

	// Mint -> Redeem round-trip: assets required to mint >= assets redeemed.
	exactShares := int64(777_777)
	paid := PreviewMint(exactShares, totalAssets, totalShares)
	gotBack := PreviewRedeem(exactShares, totalAssets+paid, totalShares+exactShares)
	if gotBack > paid {
		t.Fatalf("mint/redeem leakage: paid %d, gotBack %d", paid, gotBack)
	}

	// Withdraw -> Deposit consistency: shares burned for assets >= shares minted for same assets.
	wantAssets := int64(250_000)
	burned := PreviewWithdraw(wantAssets, totalAssets, totalShares)
	mintedSame := PreviewDeposit(wantAssets, totalAssets, totalShares)
	if burned < mintedSame {
		t.Fatalf("withdraw burned fewer shares (%d) than deposit minted (%d)", burned, mintedSame)
	}
}

func TestFirstDepositorInflationAttackDefeated(t *testing.T) {
	// Attacker deposits minimum 1 ugnot
	attackerShares := PreviewDeposit(1, 0, 0)
	if attackerShares != VirtualShares {
		t.Fatalf("expected attackerShares=%d, got %d", VirtualShares, attackerShares)
	}

	// Attacker donates 10_000_000 ugnot (10 GNOT) directly to vault
	totalAssets := int64(1 + 10_000_000)
	totalShares := attackerShares

	// Victim deposits 1_000_000 ugnot (1 GNOT)
	victimDeposit := int64(1_000_000)
	victimShares := PreviewDeposit(victimDeposit, totalAssets, totalShares)
	if victimShares == 0 {
		t.Fatal("inflation attack succeeded: victim received 0 shares")
	}

	newAssets := totalAssets + victimDeposit
	newShares := totalShares + victimShares

	victimValue := PreviewRedeem(victimShares, newAssets, newShares)
	attackerValue := PreviewRedeem(attackerShares, newAssets, newShares)

	// Victim retains >99% of deposit; attacker loses roughly half of donation to virtual dead shares.
	if victimValue < 990_000 {
		t.Fatalf("victim lost too much value: got %d from %d deposit", victimValue, victimDeposit)
	}
	if attackerValue >= 1+10_000_000 {
		t.Fatalf("attacker profited from inflation attack: spent 10000001, got %d", attackerValue)
	}
}

func TestHighWaterMarkPerformanceFee(t *testing.T) {
	// Entry at 1.0x (1_000_000), exit at 1.5x (1_500_000), 20% perf fee (2000 bps)
	fee, net := CalcHWMPerfFee(1_500_000, 1_000_000, 1_500_000, 2_000)
	if fee != 100_000 || net != 1_400_000 {
		t.Fatalf("expected fee=100000 net=140000, got fee=%d net=%d", fee, net)
	}

	// Below or at HWM -> zero performance fee
	feeZero, netZero := CalcHWMPerfFee(900_000, 1_000_000, 900_000, 2_000)
	if feeZero != 0 || netZero != 900_000 {
		t.Fatalf("expected zero fee below HWM, got fee=%d net=%d", feeZero, netZero)
	}

	// Weighted HWM on second deposit: 500M shares @ 1.0x + 500M shares @ 1.5x -> 1.25x
	hwm := UpdateWeightedHWM(500_000_000, 1_000_000, 500_000_000, 1_500_000)
	if hwm != 1_250_000 {
		t.Fatalf("expected weighted HWM=1250000, got %d", hwm)
	}
}

func TestDrawdownROIAndSlippage(t *testing.T) {
	// Peak 1_200_000, current 960_000 -> -20% (2000 bps)
	if dd := DrawdownBps(1_200_000, 960_000); dd != 2_000 {
		t.Fatalf("expected 2000 bps drawdown, got %d", dd)
	}
	// New high -> 0 drawdown
	if dd := DrawdownBps(1_200_000, 1_300_000); dd != 0 {
		t.Fatalf("expected 0 drawdown, got %d", dd)
	}
	// ROI +25% and -20%
	if roi := ROIBps(1_000_000, 1_250_000); roi != 2_500 {
		t.Fatalf("expected +2500 bps ROI, got %d", roi)
	}
	if roi := ROIBps(1_000_000, 800_000); roi != -2_000 {
		t.Fatalf("expected -2000 bps ROI, got %d", roi)
	}

	// Trade cap check: 30% of 10_000_000 = 3_000_000
	if !CheckTradeSizeCap(3_000_000, 10_000_000, 3_000) {
		t.Fatal("expected exact cap trade to pass")
	}
	if CheckTradeSizeCap(3_000_001, 10_000_000, 3_000) {
		t.Fatal("expected over-cap trade to fail")
	}

	// Slippage: 100 bps (1%) on 4_207_176 quote -> 4_165_105
	minOut := MinOutputForSlippage(4_207_176, 100)
	if minOut != 4_165_105 {
		t.Fatalf("expected minOut=4165105, got %d", minOut)
	}
}

func TestLargeMulDivNoIntermediateOverflow(t *testing.T) {
	// 5e12 * 5e12 / 1e12 = 2.5e13 (5e12*5e12 = 2.5e25 overflows int64 if naive)
	a := int64(5_000_000_000_000)
	b := int64(5_000_000_000_000)
	d := int64(1_000_000_000_000)
	got := MulDivDown(a, b, d)
	if got != 25_000_000_000_000 {
		t.Fatalf("expected 25000000000000, got %d", got)
	}
}
