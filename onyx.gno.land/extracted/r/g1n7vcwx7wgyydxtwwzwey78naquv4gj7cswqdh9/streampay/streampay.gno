// Package streampay implements the StreamPay protocol realm on Gno.land:
// continuous per-second ugnot payroll, cliff vesting, atomic multi-recipient
// split streaming, recipient transfer, top-ups, and trustless cancellation.
//
// Security design (Gno v1.8.1):
//   - Direct user-call enforcement (`cur.Previous().IsUserCall()`) on all
//     payable entrypoints reading `unsafe.OriginSend()`.
//   - Ephemeral `banker.NewBanker(BankerTypeRealmSend, cur)` never stored in state.
//   - Strict Checks-Effects-Interactions (all ledger mutations before `SendCoins`).
//   - Overflow-safe integer math via `p/.../streampay` with exact balance conservation.
//   - Full `p/nt/markdown/sanitize/v0` escaping on every user-supplied string.
package streampay

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	sp "gno.land/p/g1n7vcwx7wgyydxtwwzwey78naquv4gj7cswqdh9/streampay"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	EventStreamCreated       = "StreamCreated"
	EventStreamWithdrawn     = "StreamWithdrawn"
	EventStreamCanceled      = "StreamCanceled"
	EventStreamToppedUp      = "StreamToppedUp"
	EventRecipientTransfer   = "RecipientTransferred"
)

var (
	streamSeq      seqid.ID
	splitGroupSeq  seqid.ID
	streams        = avl.NewTree() // seqid.ID.String() -> *Stream
	accounts       = avl.NewTree() // address.String() -> *AccountStats
	totalLocked    int64
	totalStreamed  int64
	totalFunded    int64
	totalCount     int
)

func getOrCreateAccount(addr address, ts int64) *AccountStats {
	key := addr.String()
	if raw := accounts.Get(key); raw != nil {
		st := raw.(*AccountStats)
		st.LastActiveUnix = ts
		return st
	}
	st := &AccountStats{
		Address:        addr,
		LastActiveUnix: ts,
	}
	accounts.Set(key, st)
	return st
}

func mustGetStream(streamID string) *Stream {
	id, err := seqid.FromString(strings.TrimSpace(streamID))
	if err != nil {
		panic("invalid stream ID: " + streamID)
	}
	raw := streams.Get(id.String())
	if raw == nil {
		panic("stream not found: " + streamID)
	}
	return raw.(*Stream)
}

func requireSentUGNOT(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payable action requires direct user call (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT || sent[0].Amount <= 0 {
		panic("must attach positive ugnot coins only")
	}
	return sent[0].Amount
}

func sanitizeTitle(title string) string {
	clean := strings.TrimSpace(sanitize.StripBidiAndZeroWidth(sanitize.NormalizeBreaks(title)))
	if clean == "" {
		panic("title cannot be empty")
	}
	if len(clean) > MaxTitleLen {
		panic(ufmt.Sprintf("title exceeds max length of %d bytes", MaxTitleLen))
	}
	return clean
}

func validateSchedule(startOffsetSec, cliffSec, durationSec int64) (int64, int64, int64, int64) {
	if startOffsetSec < 0 || startOffsetSec > MaxStartDelay {
		panic("startOffsetSec out of allowed bounds")
	}
	if durationSec < MinDurationSec || durationSec > MaxDurationSec {
		panic(ufmt.Sprintf("durationSec must be between %d and %d", MinDurationSec, MaxDurationSec))
	}
	if cliffSec < 0 || cliffSec >= durationSec {
		panic("cliffSec must be >= 0 and < durationSec")
	}
	now := nowUnix()
	start := now + startOffsetSec
	cliff := start + cliffSec
	end := start + durationSec
	return now, start, cliff, end
}

func createStreamInternal(
	sender address,
	recipient address,
	title string,
	amount int64,
	now int64,
	start int64,
	cliff int64,
	end int64,
	cancelable bool,
	splitGroupID string,
) *Stream {
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}
	if recipient == sender {
		panic("recipient cannot be the same as sender")
	}
	if amount <= 0 {
		panic("stream amount must be positive")
	}

	nextID := streamSeq.Next()
	idStr := nextID.String()

	s := &Stream{
		ID:           idStr,
		SeqNum:       uint64(nextID),
		Title:        title,
		Sender:       sender,
		Recipient:    recipient,
		TotalAmount:  amount,
		Withdrawn:    0,
		Refunded:     0,
		StartTime:    start,
		CliffTime:    cliff,
		EndTime:      end,
		Cancelable:   cancelable,
		Status:       StatusStreaming,
		CreatedAt:    now,
		SplitGroupID: splitGroupID,
	}

	streams.Set(idStr, s)
	totalLocked += amount
	totalFunded += amount
	totalCount++

	senderStats := getOrCreateAccount(sender, now)
	senderStats.StreamsCreated++
	senderStats.TotalFunded += amount

	recipStats := getOrCreateAccount(recipient, now)
	recipStats.StreamsReceived++

	chain.Emit(
		EventStreamCreated,
		"id", idStr,
		"sender", sender.String(),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
		"start", strconv.FormatInt(start, 10),
		"cliff", strconv.FormatInt(cliff, 10),
		"end", strconv.FormatInt(end, 10),
		"cancelable", strconv.FormatBool(cancelable),
	)
	return s
}

// CreateStream locks the attached ugnot coins into a continuous linear payment stream.
func CreateStream(
	cur realm,
	recipient address,
	title string,
	startOffsetSec int64,
	cliffSec int64,
	durationSec int64,
	cancelable bool,
) string {
	amount := requireSentUGNOT(cur)
	sender := cur.Previous().Address()
	cleanTitle := sanitizeTitle(title)
	now, start, cliff, end := validateSchedule(startOffsetSec, cliffSec, durationSec)

	s := createStreamInternal(sender, recipient, cleanTitle, amount, now, start, cliff, end, cancelable, "")
	return s.ID
}

// CreateSplitStreams atomically splits the attached ugnot coins across multiple
// recipients specified as semicolon-separated "g1address:bps" pairs (total 10000 bps).
// Returns comma-separated stream IDs.
func CreateSplitStreams(
	cur realm,
	title string,
	recipientsBps string,
	startOffsetSec int64,
	cliffSec int64,
	durationSec int64,
	cancelable bool,
) string {
	total := requireSentUGNOT(cur)
	sender := cur.Previous().Address()
	cleanTitle := sanitizeTitle(title)
	now, start, cliff, end := validateSchedule(startOffsetSec, cliffSec, durationSec)

	rawPairs := strings.Split(strings.TrimSpace(recipientsBps), ";")
	if len(rawPairs) < 2 || len(rawPairs) > MaxSplitCount {
		panic(ufmt.Sprintf("split requires between 2 and %d recipients", MaxSplitCount))
	}

	addrs := make([]address, 0, len(rawPairs))
	weights := make([]int64, 0, len(rawPairs))
	for _, pair := range rawPairs {
		pair = strings.TrimSpace(pair)
		if pair == "" {
			continue
		}
		parts := strings.Split(pair, ":")
		if len(parts) != 2 {
			panic("invalid split entry (expected address:bps): " + pair)
		}
		addr := address(strings.TrimSpace(parts[0]))
		if !addr.IsValid() {
			panic("invalid split recipient address: " + string(addr))
		}
		if addr == sender {
			panic("split recipient cannot be sender")
		}
		w, err := strconv.ParseInt(strings.TrimSpace(parts[1]), 10, 64)
		if err != nil || w <= 0 {
			panic("invalid split bps weight: " + parts[1])
		}
		addrs = append(addrs, addr)
		weights = append(weights, w)
	}
	if len(addrs) < 2 {
		panic("split requires at least 2 valid recipients")
	}

	// Deterministic exact conservation split via pure package.
	amounts := sp.SplitAmounts(total, weights)
	groupID := splitGroupSeq.Next().String()

	ids := make([]string, 0, len(addrs))
	for i, addr := range addrs {
		subTitle := ufmt.Sprintf("%s [%d/%d]", cleanTitle, i+1, len(addrs))
		s := createStreamInternal(sender, addr, subTitle, amounts[i], now, start, cliff, end, cancelable, groupID)
		ids = append(ids, s.ID)
	}
	return strings.Join(ids, ",")
}

// Withdraw claims vested ugnot from a stream. Passing amount == 0 withdraws
// the full currently claimable balance.
func Withdraw(cur realm, streamID string, amount int64) int64 {
	caller := cur.Previous().Address()
	s := mustGetStream(streamID)
	if caller != s.Recipient {
		panic("only the stream recipient can withdraw")
	}
	if s.Status != StatusStreaming {
		panic("stream is not active")
	}
	if amount < 0 {
		panic("withdraw amount cannot be negative")
	}

	now := nowUnix()
	claimable := s.ClaimableAt(now)
	if claimable <= 0 {
		panic("no vested balance available to withdraw")
	}

	toWithdraw := amount
	if toWithdraw == 0 {
		toWithdraw = claimable
	} else if toWithdraw > claimable {
		panic(ufmt.Sprintf("requested %dugnot exceeds claimable %dugnot", toWithdraw, claimable))
	}

	// Checks-Effects-Interactions: update all state before sending coins.
	s.Withdrawn += toWithdraw
	totalLocked -= toWithdraw
	totalStreamed += toWithdraw
	if s.Withdrawn >= s.TotalAmount {
		s.Status = StatusCompleted
	}

	recipStats := getOrCreateAccount(caller, now)
	recipStats.TotalWithdrawn += toWithdraw

	pkgAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(pkgAddr, caller, chain.Coins{{Denom: DenomUGNOT, Amount: toWithdraw}})

	chain.Emit(
		EventStreamWithdrawn,
		"id", s.ID,
		"recipient", caller.String(),
		"amount", strconv.FormatInt(toWithdraw, 10),
		"remaining", strconv.FormatInt(s.RemainingLocked(), 10),
	)
	return toWithdraw
}

// BatchWithdraw claims the full claimable balance across multiple comma-separated stream IDs.
func BatchWithdraw(cur realm, streamIDs string) int64 {
	caller := cur.Previous().Address()
	parts := strings.Split(strings.TrimSpace(streamIDs), ",")
	if len(parts) == 0 || len(parts) > MaxSplitCount {
		panic("invalid batch size")
	}

	now := nowUnix()
	var totalOut int64
	for _, raw := range parts {
		id := strings.TrimSpace(raw)
		if id == "" {
			continue
		}
		s := mustGetStream(id)
		if caller != s.Recipient {
			panic("caller is not recipient of stream " + id)
		}
		if s.Status != StatusStreaming {
			continue
		}
		claimable := s.ClaimableAt(now)
		if claimable <= 0 {
			continue
		}
		s.Withdrawn += claimable
		totalLocked -= claimable
		totalStreamed += claimable
		totalOut += claimable
		if s.Withdrawn >= s.TotalAmount {
			s.Status = StatusCompleted
		}
		chain.Emit(
			EventStreamWithdrawn,
			"id", s.ID,
			"recipient", caller.String(),
			"amount", strconv.FormatInt(claimable, 10),
			"remaining", strconv.FormatInt(s.RemainingLocked(), 10),
		)
	}
	if totalOut <= 0 {
		panic("no claimable balance across provided streams")
	}

	recipStats := getOrCreateAccount(caller, now)
	recipStats.TotalWithdrawn += totalOut

	pkgAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(pkgAddr, caller, chain.Coins{{Denom: DenomUGNOT, Amount: totalOut}})
	return totalOut
}

// TopUpStream adds attached ugnot to an active stream and extends its EndTime
// proportionally so the continuous per-second flow rate remains smooth.
func TopUpStream(cur realm, streamID string) int64 {
	added := requireSentUGNOT(cur)
	caller := cur.Previous().Address()
	s := mustGetStream(streamID)
	if s.Status != StatusStreaming {
		panic("cannot top up an inactive stream")
	}
	now := nowUnix()
	if now >= s.EndTime {
		panic("cannot top up a fully vested stream")
	}

	newEnd := sp.TopUpNewEndTime(s.TotalAmount, s.StartTime, s.EndTime, added)
	s.TotalAmount += added
	s.EndTime = newEnd
	s.TopUpCount++
	totalLocked += added
	totalFunded += added

	callerStats := getOrCreateAccount(caller, now)
	callerStats.TotalFunded += added

	chain.Emit(
		EventStreamToppedUp,
		"id", s.ID,
		"funder", caller.String(),
		"added", strconv.FormatInt(added, 10),
		"newEnd", strconv.FormatInt(newEnd, 10),
	)
	return newEnd
}

// CancelStream stops a cancelable stream: pays any unwithdrawn vested ugnot
// to the recipient and refunds all unvested ugnot to the sender.
func CancelStream(cur realm, streamID string) {
	caller := cur.Previous().Address()
	s := mustGetStream(streamID)
	if caller != s.Sender {
		panic("only the stream sender can cancel")
	}
	if !s.Cancelable {
		panic("stream is non-cancelable")
	}
	if s.Status != StatusStreaming {
		panic("stream is not active")
	}

	now := nowUnix()
	vested := s.VestedAt(now)
	owedToRecipient := vested - s.Withdrawn
	if owedToRecipient < 0 {
		owedToRecipient = 0
	}
	refundToSender := s.TotalAmount - vested
	if refundToSender < 0 {
		refundToSender = 0
	}
	lockedBefore := s.RemainingLocked()

	// Effects before interactions.
	s.Withdrawn += owedToRecipient
	s.Refunded = refundToSender
	s.Status = StatusCanceled
	s.CanceledAt = now
	totalLocked -= lockedBefore
	totalStreamed += owedToRecipient

	senderStats := getOrCreateAccount(s.Sender, now)
	senderStats.StreamsCanceled++
	if owedToRecipient > 0 {
		recipStats := getOrCreateAccount(s.Recipient, now)
		recipStats.TotalWithdrawn += owedToRecipient
	}

	pkgAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if owedToRecipient > 0 {
		b.SendCoins(pkgAddr, s.Recipient, chain.Coins{{Denom: DenomUGNOT, Amount: owedToRecipient}})
	}
	if refundToSender > 0 {
		b.SendCoins(pkgAddr, s.Sender, chain.Coins{{Denom: DenomUGNOT, Amount: refundToSender}})
	}

	chain.Emit(
		EventStreamCanceled,
		"id", s.ID,
		"sender", s.Sender.String(),
		"recipient", s.Recipient.String(),
		"recipientPaid", strconv.FormatInt(owedToRecipient, 10),
		"senderRefunded", strconv.FormatInt(refundToSender, 10),
	)
}

// TransferRecipient lets the current recipient reassign future withdrawals of an active stream.
func TransferRecipient(cur realm, streamID string, newRecipient address) {
	caller := cur.Previous().Address()
	s := mustGetStream(streamID)
	if caller != s.Recipient {
		panic("only the current recipient can transfer stream ownership")
	}
	if s.Status != StatusStreaming {
		panic("cannot transfer an inactive stream")
	}
	if !newRecipient.IsValid() || newRecipient == s.Recipient || newRecipient == s.Sender {
		panic("invalid new recipient address")
	}

	oldRecipient := s.Recipient
	s.Recipient = newRecipient
	now := nowUnix()
	newStats := getOrCreateAccount(newRecipient, now)
	newStats.StreamsReceived++

	chain.Emit(
		EventRecipientTransfer,
		"id", s.ID,
		"from", oldRecipient.String(),
		"to", newRecipient.String(),
	)
}

// Read-only protocol metrics exported for inter-realm composability & tests.
func StreamCount() int     { return totalCount }
func TotalLocked() int64   { return totalLocked }
func TotalStreamed() int64 { return totalStreamed }
func TotalFunded() int64   { return totalFunded }
