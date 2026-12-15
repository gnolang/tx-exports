// Package streamkeep implements real-time GNOT payment streaming, cliff
// vesting, pro-rata cancellation, and recipient handoff on Gno.land.
package streamkeep

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g13e4z0e3dqmnujt3g5gvdwvt2ewema3wzn3r8fr/streammath"
)

const (
	maxLabelLen    = 64
	minDurationSec = 10
	maxEventsKept  = 200
)

// Stream represents one locked ugnot payment stream.
type Stream struct {
	ID             int64
	Sender         address
	Recipient      address
	Label          string
	TotalUgnot     int64
	WithdrawnUgnot int64
	StartTime      int64
	CliffTime      int64
	EndTime        int64
	Cancelable     bool
	Canceled       bool
	CanceledAt     int64
	RefundedUgnot  int64
	CreatedHeight  int64
}

// ActivityEvent records an immutable on-chain lifecycle action.
type ActivityEvent struct {
	ID          int64
	StreamID    int64
	Kind        string
	Actor       address
	AmountUgnot int64
	Note        string
	Timestamp   int64
}

var (
	streams             []*Stream
	events              []*ActivityEvent
	nextStreamID        int64 = 1
	nextEventID         int64 = 1
	totalDepositedUgnot int64
	totalWithdrawnUgnot int64
	totalRefundedUgnot  int64
	realmAddr           address
	realmPkgPath        string
)

func init(cur realm) {
	realmAddr = cur.Address()
	realmPkgPath = cur.PkgPath()
}

func getStream(id int64) *Stream {
	if id <= 0 || id > int64(len(streams)) {
		panic("streamkeep: stream not found")
	}
	return streams[id-1]
}

func sanitizeLabel(label string) string {
	label = strings.TrimSpace(label)
	if label == "" {
		return "Untitled Stream"
	}
	if len(label) > maxLabelLen {
		label = label[:maxLabelLen]
	}
	return label
}

func appendEvent(streamID int64, kind string, actor address, amount int64, note string, ts int64) {
	ev := &ActivityEvent{
		ID:          nextEventID,
		StreamID:    streamID,
		Kind:        kind,
		Actor:       actor,
		AmountUgnot: amount,
		Note:        note,
		Timestamp:   ts,
	}
	nextEventID++
	events = append(events, ev)
	if len(events) > maxEventsKept {
		events = events[len(events)-maxEventsKept:]
	}
}

// CreateStream locks sent ugnot into a linear vesting stream with optional cliff
// and revocability. Caller must send >0 ugnot in the same transaction.
func CreateStream(
	cur realm,
	recipient address,
	label string,
	startDelaySec int64,
	cliffSec int64,
	durationSec int64,
	cancelable bool,
) int64 {
	runtime.AssertOriginCall()
	sender := cur.Previous().Address()
	amount := unsafe.OriginSend().AmountOf("ugnot")
	return createStream(sender, recipient, amount, label, startDelaySec, cliffSec, durationSec, cancelable)
}

func createStream(
	sender address,
	recipient address,
	amount int64,
	label string,
	startDelaySec int64,
	cliffSec int64,
	durationSec int64,
	cancelable bool,
) int64 {
	if !recipient.IsValid() {
		panic("streamkeep: invalid recipient address")
	}
	if recipient == sender {
		panic("streamkeep: sender and recipient must differ")
	}
	if startDelaySec < 0 {
		panic("streamkeep: startDelaySec must be >= 0")
	}
	if durationSec < minDurationSec {
		panic("streamkeep: durationSec must be >= 10")
	}
	if cliffSec < 0 || cliffSec > durationSec {
		panic("streamkeep: cliffSec must be between 0 and durationSec")
	}
	if amount <= 0 {
		panic("streamkeep: must attach > 0 ugnot")
	}

	now := time.Now().Unix()
	start := now + startDelaySec
	cliff := start + cliffSec
	end := start + durationSec
	cleanLabel := sanitizeLabel(label)

	id := nextStreamID
	nextStreamID++

	s := &Stream{
		ID:            id,
		Sender:        sender,
		Recipient:     recipient,
		Label:         cleanLabel,
		TotalUgnot:    amount,
		StartTime:     start,
		CliffTime:     cliff,
		EndTime:       end,
		Cancelable:    cancelable,
		CreatedHeight: runtime.ChainHeight(),
	}
	streams = append(streams, s)
	totalDepositedUgnot += amount

	appendEvent(id, "CREATED", sender, amount, cleanLabel, now)
	chain.Emit(
		"StreamCreated",
		"id", strconv.FormatInt(id, 10),
		"sender", string(sender),
		"recipient", string(recipient),
		"amountUgnot", strconv.FormatInt(amount, 10),
		"cancelable", strconv.FormatBool(cancelable),
	)
	return id
}

// TopUp adds additional ugnot to an existing non-canceled stream.
func TopUp(cur realm, id int64) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	amount := unsafe.OriginSend().AmountOf("ugnot")
	return topUp(caller, id, amount)
}

func topUp(caller address, id int64, amount int64) int64 {
	s := getStream(id)
	if s.Canceled {
		panic("streamkeep: cannot top up canceled stream")
	}
	if amount <= 0 {
		panic("streamkeep: must attach > 0 ugnot")
	}

	s.TotalUgnot += amount
	totalDepositedUgnot += amount
	now := time.Now().Unix()

	appendEvent(id, "TOPPED_UP", caller, amount, "Added funds to stream", now)
	chain.Emit(
		"StreamToppedUp",
		"id", strconv.FormatInt(id, 10),
		"caller", string(caller),
		"addedUgnot", strconv.FormatInt(amount, 10),
		"newTotalUgnot", strconv.FormatInt(s.TotalUgnot, 10),
	)
	return s.TotalUgnot
}

// Withdraw settles accrued ugnot to the stream recipient.
// Passing requestedUgnot <= 0 withdraws all currently claimable ugnot.
func Withdraw(cur realm, id int64, requestedUgnot int64) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return withdraw(b, cur.Address(), caller, id, requestedUgnot)
}

func withdraw(b banker.Banker, rAddr, caller address, id int64, requestedUgnot int64) int64 {
	s := getStream(id)
	if caller != s.Recipient {
		panic("streamkeep: only recipient can withdraw")
	}
	if s.Canceled {
		panic("streamkeep: stream already canceled and settled")
	}

	now := time.Now().Unix()
	avail := streammath.CalcWithdrawable(s.TotalUgnot, s.WithdrawnUgnot, s.StartTime, s.CliffTime, s.EndTime, now)
	if avail <= 0 {
		panic("streamkeep: nothing withdrawable yet")
	}

	claim := avail
	if requestedUgnot > 0 && requestedUgnot < avail {
		claim = requestedUgnot
	}

	b.SendCoins(rAddr, s.Recipient, chain.NewCoins(chain.NewCoin("ugnot", claim)))

	s.WithdrawnUgnot += claim
	totalWithdrawnUgnot += claim

	appendEvent(id, "WITHDRAWN", caller, claim, streammath.FormatGNOT(claim), now)
	chain.Emit(
		"StreamWithdrawn",
		"id", strconv.FormatInt(id, 10),
		"recipient", string(s.Recipient),
		"amountUgnot", strconv.FormatInt(claim, 10),
	)
	return claim
}

// Cancel stops a cancelable stream, settling accrued ugnot to the recipient
// and refunding the unvested remainder to the sender atomically.
func Cancel(cur realm, id int64) (int64, int64) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return cancel(b, cur.Address(), caller, id)
}

func cancel(b banker.Banker, rAddr, caller address, id int64) (int64, int64) {
	s := getStream(id)
	if caller != s.Sender {
		panic("streamkeep: only sender can cancel")
	}
	if !s.Cancelable {
		panic("streamkeep: stream is irrevocable")
	}
	if s.Canceled {
		panic("streamkeep: stream already canceled")
	}

	now := time.Now().Unix()
	toRecipient, toSender := streammath.CalcCancelSplit(
		s.TotalUgnot, s.WithdrawnUgnot, s.StartTime, s.CliffTime, s.EndTime, now,
	)

	if toRecipient > 0 {
		b.SendCoins(rAddr, s.Recipient, chain.NewCoins(chain.NewCoin("ugnot", toRecipient)))
		totalWithdrawnUgnot += toRecipient
	}
	if toSender > 0 {
		b.SendCoins(rAddr, s.Sender, chain.NewCoins(chain.NewCoin("ugnot", toSender)))
		totalRefundedUgnot += toSender
	}

	s.WithdrawnUgnot += toRecipient
	s.RefundedUgnot = toSender
	s.Canceled = true
	s.CanceledAt = now

	appendEvent(id, "CANCELED", caller, toSender, "Settled "+streammath.FormatGNOT(toRecipient)+" / Refunded "+streammath.FormatGNOT(toSender), now)
	chain.Emit(
		"StreamCanceled",
		"id", strconv.FormatInt(id, 10),
		"sender", string(s.Sender),
		"toRecipientUgnot", strconv.FormatInt(toRecipient, 10),
		"toSenderUgnot", strconv.FormatInt(toSender, 10),
	)
	return toRecipient, toSender
}

// TransferRecipient hands future claim rights to a new recipient address.
func TransferRecipient(cur realm, id int64, newRecipient address) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	transferRecipient(caller, id, newRecipient)
}

func transferRecipient(caller address, id int64, newRecipient address) {
	s := getStream(id)
	if caller != s.Recipient {
		panic("streamkeep: only current recipient can transfer")
	}
	if s.Canceled {
		panic("streamkeep: cannot transfer canceled stream")
	}
	if !newRecipient.IsValid() {
		panic("streamkeep: invalid new recipient address")
	}
	if newRecipient == s.Sender {
		panic("streamkeep: recipient cannot be sender")
	}
	if newRecipient == s.Recipient {
		panic("streamkeep: recipient unchanged")
	}

	s.Recipient = newRecipient
	now := time.Now().Unix()
	appendEvent(id, "TRANSFERRED", caller, 0, "Transferred to "+string(newRecipient), now)
	chain.Emit(
		"RecipientTransferred",
		"id", strconv.FormatInt(id, 10),
		"from", string(caller),
		"to", string(newRecipient),
	)
}

// StreamCount returns total created streams.
func StreamCount() int64 {
	return int64(len(streams))
}

func streamStatus(s *Stream, now int64) string {
	if s.Canceled {
		return "CANCELED"
	}
	if s.WithdrawnUgnot >= s.TotalUgnot {
		return "COMPLETED"
	}
	if now < s.StartTime {
		return "SCHEDULED"
	}
	if now < s.CliffTime {
		return "CLIFF_LOCKED"
	}
	if now >= s.EndTime {
		return "SETTLEABLE"
	}
	return "STREAMING"
}

func escapeJSON(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteByte(' ')
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}

func streamToJSON(s *Stream, now int64) string {
	evalAt := now
	if s.Canceled && s.CanceledAt > 0 {
		evalAt = s.CanceledAt
	}
	vested := streammath.CalcVested(s.TotalUgnot, s.StartTime, s.CliffTime, s.EndTime, evalAt)
	if s.Canceled {
		vested = s.WithdrawnUgnot
	}
	claimable := int64(0)
	if !s.Canceled {
		claimable = streammath.CalcWithdrawable(s.TotalUgnot, s.WithdrawnUgnot, s.StartTime, s.CliffTime, s.EndTime, now)
	}
	bps := streammath.ProgressBps(s.TotalUgnot, vested)

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(s.ID, 10))
	sb.WriteString(`,"sender":"`)
	sb.WriteString(string(s.Sender))
	sb.WriteString(`","recipient":"`)
	sb.WriteString(string(s.Recipient))
	sb.WriteString(`","label":"`)
	sb.WriteString(escapeJSON(s.Label))
	sb.WriteString(`","totalUgnot":`)
	sb.WriteString(strconv.FormatInt(s.TotalUgnot, 10))
	sb.WriteString(`,"withdrawnUgnot":`)
	sb.WriteString(strconv.FormatInt(s.WithdrawnUgnot, 10))
	sb.WriteString(`,"refundedUgnot":`)
	sb.WriteString(strconv.FormatInt(s.RefundedUgnot, 10))
	sb.WriteString(`,"vestedUgnot":`)
	sb.WriteString(strconv.FormatInt(vested, 10))
	sb.WriteString(`,"claimableUgnot":`)
	sb.WriteString(strconv.FormatInt(claimable, 10))
	sb.WriteString(`,"progressBps":`)
	sb.WriteString(strconv.FormatInt(bps, 10))
	sb.WriteString(`,"startTime":`)
	sb.WriteString(strconv.FormatInt(s.StartTime, 10))
	sb.WriteString(`,"cliffTime":`)
	sb.WriteString(strconv.FormatInt(s.CliffTime, 10))
	sb.WriteString(`,"endTime":`)
	sb.WriteString(strconv.FormatInt(s.EndTime, 10))
	sb.WriteString(`,"cancelable":`)
	sb.WriteString(strconv.FormatBool(s.Cancelable))
	sb.WriteString(`,"canceled":`)
	sb.WriteString(strconv.FormatBool(s.Canceled))
	sb.WriteString(`,"canceledAt":`)
	sb.WriteString(strconv.FormatInt(s.CanceledAt, 10))
	sb.WriteString(`,"status":"`)
	sb.WriteString(streamStatus(s, now))
	sb.WriteString(`","createdHeight":`)
	sb.WriteString(strconv.FormatInt(s.CreatedHeight, 10))
	sb.WriteByte('}')
	return sb.String()
}

// StatsJSON returns protocol-wide telemetry plus live vault balance from the bank.
func StatsJSON() string {
	now := time.Now().Unix()
	rb := banker.NewReadonlyBanker()
	vaultBal := int64(0)
	if realmAddr != "" {
		vaultBal = rb.GetCoin(realmAddr, "ugnot")
	}

	activeCount := 0
	irrevocableCount := 0
	canceledCount := 0
	for _, s := range streams {
		if s.Canceled {
			canceledCount++
			continue
		}
		if s.WithdrawnUgnot < s.TotalUgnot {
			activeCount++
		}
		if !s.Cancelable {
			irrevocableCount++
		}
	}

	var sb strings.Builder
	sb.WriteString(`{"now":`)
	sb.WriteString(strconv.FormatInt(now, 10))
	sb.WriteString(`,"chainId":"`)
	sb.WriteString(escapeJSON(runtime.ChainID()))
	sb.WriteString(`","height":`)
	sb.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	sb.WriteString(`,"vaultBalanceUgnot":`)
	sb.WriteString(strconv.FormatInt(vaultBal, 10))
	sb.WriteString(`,"totalDepositedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalDepositedUgnot, 10))
	sb.WriteString(`,"totalWithdrawnUgnot":`)
	sb.WriteString(strconv.FormatInt(totalWithdrawnUgnot, 10))
	sb.WriteString(`,"totalRefundedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalRefundedUgnot, 10))
	sb.WriteString(`,"streamCount":`)
	sb.WriteString(strconv.Itoa(len(streams)))
	sb.WriteString(`,"activeCount":`)
	sb.WriteString(strconv.Itoa(activeCount))
	sb.WriteString(`,"irrevocableCount":`)
	sb.WriteString(strconv.Itoa(irrevocableCount))
	sb.WriteString(`,"canceledCount":`)
	sb.WriteString(strconv.Itoa(canceledCount))
	sb.WriteByte('}')
	return sb.String()
}

// StreamsJSON returns the most recent streams as a JSON array.
func StreamsJSON(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	now := time.Now().Unix()
	var sb strings.Builder
	sb.WriteByte('[')
	count := 0
	for i := len(streams) - 1; i >= 0 && count < limit; i-- {
		if count > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(streamToJSON(streams[i], now))
		count++
	}
	sb.WriteByte(']')
	return sb.String()
}

// StreamJSON returns a single stream as JSON.
func StreamJSON(id int64) string {
	s := getStream(id)
	return streamToJSON(s, time.Now().Unix())
}

// EventsJSON returns the most recent lifecycle events as a JSON array.
func EventsJSON(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	var sb strings.Builder
	sb.WriteByte('[')
	count := 0
	for i := len(events) - 1; i >= 0 && count < limit; i-- {
		ev := events[i]
		if count > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"id":`)
		sb.WriteString(strconv.FormatInt(ev.ID, 10))
		sb.WriteString(`,"streamId":`)
		sb.WriteString(strconv.FormatInt(ev.StreamID, 10))
		sb.WriteString(`,"kind":"`)
		sb.WriteString(escapeJSON(ev.Kind))
		sb.WriteString(`","actor":"`)
		sb.WriteString(string(ev.Actor))
		sb.WriteString(`","amountUgnot":`)
		sb.WriteString(strconv.FormatInt(ev.AmountUgnot, 10))
		sb.WriteString(`,"note":"`)
		sb.WriteString(escapeJSON(ev.Note))
		sb.WriteString(`","timestamp":`)
		sb.WriteString(strconv.FormatInt(ev.Timestamp, 10))
		sb.WriteByte('}')
		count++
	}
	sb.WriteByte(']')
	return sb.String()
}
