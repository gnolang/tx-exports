package tavernstream

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/g1kzl2zw5a3py0t8nv3ppmkcell5me0ru5xlt9v0/streammath"
)

// CreateStream locks all attached ugnot into a linear vesting stream with optional cliff.
// Parameters:
//   - recipient: bech32 address of the beneficiary
//   - title: human-readable stream label (e.g. "Core Contributor Grant Q4")
//   - cliffSeconds: seconds from now before any tokens vest (0 = no cliff)
//   - durationSeconds: total vesting duration in seconds (must be > 0 and >= cliffSeconds)
//   - cancelable: whether the sponsor may cancel unvested tokens later
func CreateStream(
	cur realm,
	recipient address,
	title string,
	cliffSeconds int64,
	durationSeconds int64,
	cancelable bool,
) uint64 {
	sponsor, amount := requireOriginUgnot(cur)
	if !recipient.IsValid() || recipient == sponsor {
		panic("tavernstream: invalid recipient address")
	}
	cleanTitle := validateTitle(title)
	if durationSeconds <= 0 {
		panic("tavernstream: durationSeconds must be > 0")
	}
	if cliffSeconds < 0 || cliffSeconds > durationSeconds {
		panic("tavernstream: cliffSeconds must be in [0, durationSeconds]")
	}

	now := time.Now().Unix()
	id := streamSeq.Next()
	st := &Stream{
		ID:          uint64(id),
		Sponsor:     sponsor,
		Recipient:   recipient,
		Title:       cleanTitle,
		TotalAmount: amount,
		Claimed:     0,
		StartTime:   now,
		CliffTime:   now + cliffSeconds,
		EndTime:     now + durationSeconds,
		Cancelable:  cancelable,
		Status:      StreamActive,
		CreatedAt:   now,
	}

	streams.Set(id.String(), st)
	totalLockedUgnot += amount

	chain.Emit(
		"StreamCreated",
		"id", strconv.FormatUint(st.ID, 10),
		"sponsor", sponsor.String(),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return st.ID
}

// ClaimStream transfers all currently vested, unclaimed ugnot for stream `streamID` to its recipient.
// Callable by the recipient (or sponsor as a push convenience).
func ClaimStream(cur realm, streamID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	st := mustGetStream(streamID)
	if st.Status != StreamActive {
		panic("tavernstream: stream is not active")
	}
	if caller != st.Recipient && caller != st.Sponsor {
		panic("tavernstream: only recipient or sponsor may claim")
	}

	now := time.Now().Unix()
	claimable := streammath.ComputeClaimable(
		st.TotalAmount,
		st.Claimed,
		st.StartTime,
		st.CliffTime,
		st.EndTime,
		now,
	)
	if claimable <= 0 {
		panic("tavernstream: nothing claimable yet")
	}

	// Checks-Effects-Interactions
	st.Claimed += claimable
	totalLockedUgnot -= claimable
	totalDisbursedUgnot += claimable
	if st.Claimed == st.TotalAmount {
		st.Status = StreamCompleted
	}

	sendUgnot(cur, st.Recipient, claimable)

	chain.Emit(
		"StreamClaimed",
		"id", strconv.FormatUint(st.ID, 10),
		"recipient", st.Recipient.String(),
		"amount", strconv.FormatInt(claimable, 10),
	)
	return claimable
}

// CancelStream terminates a cancelable active stream:
// accrued unvested balance returns to sponsor; accrued vested balance goes to recipient.
func CancelStream(cur realm, streamID uint64) (toRecipient int64, toSponsor int64) {
	if !cur.Previous().IsUserCall() {
		panic("tavernstream: only direct user calls accepted")
	}
	caller := cur.Previous().Address()
	st := mustGetStream(streamID)
	if st.Status != StreamActive {
		panic("tavernstream: stream is not active")
	}
	if !st.Cancelable {
		panic("tavernstream: stream is irrevocable")
	}
	if caller != st.Sponsor {
		panic("tavernstream: only sponsor may cancel stream")
	}

	now := time.Now().Unix()
	toRecipient, toSponsor = streammath.ComputeCancellationSplit(
		st.TotalAmount,
		st.Claimed,
		st.StartTime,
		st.CliffTime,
		st.EndTime,
		now,
	)
	remaining := st.TotalAmount - st.Claimed
	if toRecipient+toSponsor != remaining {
		panic("tavernstream: conservation invariant violated")
	}

	st.Claimed += toRecipient
	st.Refunded = toSponsor
	st.Status = StreamCancelled
	st.CancelledAt = now
	totalLockedUgnot -= remaining
	totalDisbursedUgnot += toRecipient
	totalRefundedUgnot += toSponsor

	if toRecipient > 0 {
		sendUgnot(cur, st.Recipient, toRecipient)
	}
	if toSponsor > 0 {
		sendUgnot(cur, st.Sponsor, toSponsor)
	}

	chain.Emit(
		"StreamCancelled",
		"id", strconv.FormatUint(st.ID, 10),
		"to_recipient", strconv.FormatInt(toRecipient, 10),
		"to_sponsor", strconv.FormatInt(toSponsor, 10),
	)
	return toRecipient, toSponsor
}

// PreviewClaimable returns the exact ugnot currently claimable for `streamID` at current chain time.
func PreviewClaimable(streamID uint64) int64 {
	st := mustGetStream(streamID)
	if st.Status != StreamActive {
		return 0
	}
	return streammath.ComputeClaimable(
		st.TotalAmount,
		st.Claimed,
		st.StartTime,
		st.CliffTime,
		st.EndTime,
		time.Now().Unix(),
	)
}

func mustGetStream(streamID uint64) *Stream {
	if streamID == 0 {
		panic("tavernstream: invalid stream ID")
	}
	st, ok := streams.Get(parseUint64ID(streamID)).(*Stream)
	if !ok {
		panic("tavernstream: stream not found")
	}
	return st
}
