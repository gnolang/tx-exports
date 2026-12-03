package quorumvault

import (
	"chain"
	"chain/banker"
	"strconv"
	"time"
)

// computeVestedUgnot returns deterministic vested ugnot at `nowUnix`.
func computeVestedUgnot(s *PaymentStream, nowUnix int64) int64 {
	if s.Cancelled {
		return s.TotalUgnot - s.RefundedUgnot
	}
	if nowUnix < s.StartUnix || nowUnix < s.CliffUnix {
		return 0
	}
	if nowUnix >= s.EndUnix {
		return s.TotalUgnot
	}
	elapsed := nowUnix - s.StartUnix
	duration := s.EndUnix - s.StartUnix
	return mulDivFloor(s.TotalUgnot, elapsed, duration)
}

func computeClaimableUgnot(s *PaymentStream, nowUnix int64) int64 {
	vested := computeVestedUgnot(s, nowUnix)
	if vested <= s.ClaimedUgnot {
		return 0
	}
	return vested - s.ClaimedUgnot
}

func streamStatusAt(s *PaymentStream, nowUnix int64) string {
	if s.Cancelled {
		return "cancelled"
	}
	if nowUnix < s.StartUnix {
		return "scheduled"
	}
	if nowUnix >= s.EndUnix {
		return "completed"
	}
	return "streaming"
}

// ClaimStream withdraws all vested, unclaimed ugnot for the stream recipient.
func ClaimStream(cur realm, streamID uint64) int64 {
	caller := cur.Previous().Address()
	s := mustGetStream(streamID)
	require(caller == s.Recipient, "only stream recipient can claim")

	nowUnix := time.Now().Unix()
	claimable := computeClaimableUgnot(s, nowUnix)
	require(claimable > 0, "no claimable ugnot accrued yet")

	v := mustGetVault(s.VaultID)
	require(v.LockedStreamUgnot >= claimable, "stream escrow invariant violation")

	// Checks-Effects-Interactions: update state prior to coin transfer
	s.ClaimedUgnot += claimable
	v.LockedStreamUgnot -= claimable

	recordEvent(
		v.ID,
		"STREAM_CLAIMED",
		caller,
		"Claimed "+strconv.FormatInt(claimable, 10)+" ugnot from Stream #"+strconv.FormatUint(s.ID, 10),
		claimable,
		nowUnix,
	)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), s.Recipient, chain.Coins{{"ugnot", claimable}})

	return claimable
}

// executeCancelStream settles accrued vested coins to the recipient and returns unvested coins to the vault.
func executeCancelStream(cur realm, v *Vault, s *PaymentStream, actor address, nowUnix int64) {
	require(!s.Cancelled, "stream already cancelled")
	require(s.Cancelable, "stream is non-cancelable")
	require(nowUnix < s.EndUnix, "stream already completed")

	vested := computeVestedUgnot(s, nowUnix)
	unpaidVested := int64(0)
	if vested > s.ClaimedUgnot {
		unpaidVested = vested - s.ClaimedUgnot
	}
	unvestedRefund := s.TotalUgnot - vested
	totalEscrowRelease := unpaidVested + unvestedRefund

	require(v.LockedStreamUgnot >= totalEscrowRelease, "vault stream escrow mismatch")

	// Effects first
	s.ClaimedUgnot = vested
	s.RefundedUgnot = unvestedRefund
	s.Cancelled = true
	s.CancelledAt = nowUnix

	v.LockedStreamUgnot -= totalEscrowRelease
	v.BalanceUgnot += unvestedRefund

	recordEvent(
		v.ID,
		"STREAM_CANCELLED",
		actor,
		"Cancelled Stream #"+strconv.FormatUint(s.ID, 10)+" (settled "+strconv.FormatInt(unpaidVested, 10)+" ugnot, refunded "+strconv.FormatInt(unvestedRefund, 10)+" ugnot)",
		unvestedRefund,
		nowUnix,
	)

	// Interaction last: send accrued unpaid vested balance directly to recipient
	if unpaidVested > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), s.Recipient, chain.Coins{{"ugnot", unpaidVested}})
	}
}
