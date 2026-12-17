package lp_vault

import (
	"chain"
	"strconv"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/types"
)

func escrowedLPSharesOf(addr address, isSenior bool) uint64 {
	if !addr.IsValid() {
		return 0
	}
	var v any
	if isSenior {
		v = escrowedLPSenior.Get(addr.String())
	} else {
		v = escrowedLPJunior.Get(addr.String())
	}
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func addEscrowedLPShares(addr address, isSenior bool, amt uint64) {
	if amt == 0 {
		return
	}
	curVal := escrowedLPSharesOf(addr, isSenior)
	nextVal, ok := addU64(curVal, amt)
	if !ok {
		panic(ErrInvalidAmount)
	}
	if isSenior {
		escrowedLPSenior.Set(addr.String(), nextVal)
	} else {
		escrowedLPJunior.Set(addr.String(), nextVal)
	}
}

func subEscrowedLPShares(addr address, isSenior bool, amt uint64) {
	if amt == 0 {
		return
	}
	curVal := escrowedLPSharesOf(addr, isSenior)
	if curVal < amt {
		panic(ErrInsufficientPend)
	}
	nextVal := curVal - amt
	if isSenior {
		if nextVal == 0 {
			escrowedLPSenior.Remove(addr.String())
		} else {
			escrowedLPSenior.Set(addr.String(), nextVal)
		}
	} else {
		if nextVal == 0 {
			escrowedLPJunior.Remove(addr.String())
		} else {
			escrowedLPJunior.Set(addr.String(), nextVal)
		}
	}
}

func LockPendingLPDeposit(cur realm, provider address, amountAusdc uint64) {
	assertEngine(cur)
	if paused || closeOnly {
		panic(ErrPaused)
	}
	if !provider.IsValid() || amountAusdc == 0 || amountAusdc > uint64(1<<62) {
		panic(ErrInvalidAmount)
	}
	nextPend, ok := addU64(pendingLPDepositAusdc, amountAusdc)
	if !ok {
		panic(ErrInvalidAmount)
	}
	stableTransferFrom(cur, provider, selfAddr, int64(amountAusdc))
	pendingLPDepositAusdc = nextPend
	chain.Emit(
		"PendingLPDepositLocked",
		"provider", provider.String(),
		"amount_ausdc", strconv.FormatUint(amountAusdc, 10),
	)
}

// ReleasePendingLPDeposit refunds escrowed LP deposit aUSDC even while paused so emergency cancellations never lock funds.
func ReleasePendingLPDeposit(cur realm, provider address, amountAusdc uint64) {
	assertEngine(cur)
	if !provider.IsValid() || amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	if pendingLPDepositAusdc < amountAusdc {
		panic(ErrInsufficientPend)
	}
	pendingLPDepositAusdc -= amountAusdc
	stableTransfer(cur, provider, int64(amountAusdc))
	chain.Emit(
		"PendingLPDepositReleased",
		"provider", provider.String(),
		"amount_ausdc", strconv.FormatUint(amountAusdc, 10),
	)
}

func LockPendingLPShares(cur realm, provider address, tranche string, shares uint64) {
	LockPendingLPSharesChecked(cur, provider, tranche, shares, true)
}

func LockPendingLPSharesChecked(cur realm, provider address, tranche string, shares uint64, zeroReserved bool) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	if !provider.IsValid() || shares == 0 || shares > uint64(1<<62) {
		panic(ErrInvalidAmount)
	}
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	isSenior := norm == types.TrancheSenior
	targetLedger := alp
	if isSenior {
		targetLedger = alpSenior
	}
	if !(closeOnly && zeroReserved) {
		if isSenior {
			assertSeniorTransferCooldownElapsed(provider)
		} else {
			assertTransferCooldownElapsed(provider)
		}
	}
	if targetLedger.BalanceOf(provider) < int64(shares) {
		panic(ErrInsufficientPool)
	}
	var nextPend uint64
	var ok bool
	if isSenior {
		nextPend, ok = addU64(pendingLPSharesSenior, shares)
	} else {
		nextPend, ok = addU64(pendingLPSharesJunior, shares)
	}
	if !ok {
		panic(ErrInvalidAmount)
	}

	checkErr(targetLedger.Transfer(provider, selfAddr, int64(shares)))
	if isSenior {
		pendingLPSharesSenior = nextPend
	} else {
		pendingLPSharesJunior = nextPend
	}
	addEscrowedLPShares(provider, isSenior, shares)
	chain.Emit(
		"PendingLPSharesLocked",
		"provider", provider.String(),
		"tranche", norm,
		"shares", strconv.FormatUint(shares, 10),
	)
}

// ReleasePendingLPShares returns escrowed LP shares to the provider even while paused.
func ReleasePendingLPShares(cur realm, provider address, tranche string, shares uint64) {
	assertEngine(cur)
	if !provider.IsValid() || shares == 0 {
		panic(ErrInvalidAmount)
	}
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	isSenior := norm == types.TrancheSenior
	targetLedger := alp
	if isSenior {
		if pendingLPSharesSenior < shares {
			panic(ErrInsufficientPend)
		}
		targetLedger = alpSenior
	} else if pendingLPSharesJunior < shares {
		panic(ErrInsufficientPend)
	}
	subEscrowedLPShares(provider, isSenior, shares)
	if isSenior {
		pendingLPSharesSenior -= shares
	} else {
		pendingLPSharesJunior -= shares
	}
	checkErr(targetLedger.Transfer(selfAddr, provider, int64(shares)))
	chain.Emit(
		"PendingLPSharesReleased",
		"provider", provider.String(),
		"tranche", norm,
		"shares", strconv.FormatUint(shares, 10),
	)
}

func MintFromPendingLPTranche(
	cur realm,
	provider address,
	tranche string,
	amountAusdc uint64,
	minSharesOut uint64,
	netTraderUPnLUSD types_v2.I128,
) uint64 {
	assertEngine(cur)
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	return mintLPInternal(cur, provider, norm, amountAusdc, minSharesOut, netTraderUPnLUSD, true)
}

func BurnFromEscrowedLPTranche(
	cur realm,
	provider address,
	tranche string,
	shares uint64,
	minOutAusdc uint64,
	netTraderUPnLUSD types_v2.I128,
	totalReservedUSD uint64,
) uint64 {
	assertEngine(cur)
	if totalUnpaidClaimsAusdc > claimableAusdc {
		panic(ErrUnpaidClaimsPending)
	}
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	return burnLPInternal(cur, provider, norm, shares, minOutAusdc, netTraderUPnLUSD, totalReservedUSD, true)
}
