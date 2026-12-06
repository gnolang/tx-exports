// Package hourglass implements a programmable vesting curves and payment
// streaming vault on Gno.land (onyx-1).
//
// Unlike linear-only stream contracts, Hourglass supports four deterministic
// unlock curve shapes powered by the reusable gno.land/p/hourglass/curves
// package: Linear, Stepped (discrete tranches), Backloaded (t^2 convex), and
// Frontloaded (1-(1-t)^2 concave), with optional cliffs, irrevocable or
// cancelable mode, recipient transfer, top-ups, and live vault solvency checks.
package hourglass

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g163vla4kt6wd2aghv0qwyazjuvtw30npuy92yk7/curves"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	DenomUGNOT    = "ugnot"
	MaxLabelRunes = 80
	// MaxDurationSec caps schedules at ~100 years to guard against absurd timestamps.
	MaxDurationSec int64 = 100 * 365 * 24 * 3600
	// MaxStartOffsetSec caps delayed starts at ~10 years.
	MaxStartOffsetSec int64 = 10 * 365 * 24 * 3600
)

// Stream represents a single funded vesting schedule in the Hourglass vault.
type Stream struct {
	ID             uint64
	Sender         address
	Recipient      address
	Label          string
	Schedule       curves.Schedule
	Withdrawn      int64
	Cancelable     bool
	Canceled       bool
	CanceledAt     int64
	VestedAtCancel int64
	CreatedAt      int64
	Settled        bool
}

var (
	realmAddr address
	realmPath string

	nextID      seqid.ID
	streams     *avl.Tree // seqid.ID.String() -> *Stream
	bySender    *avl.Tree // "<addr>/<idKey>" -> uint64
	byRecipient *avl.Tree // "<addr>/<idKey>" -> uint64

	totalDeposited int64
	totalWithdrawn int64
	totalRefunded  int64
	activeCount    int64
	totalStreams   int64
)

func init(cur realm) {
	realmAddr = cur.Address()
	realmPath = cur.PkgPath()
	streams = avl.NewTree()
	bySender = avl.NewTree()
	byRecipient = avl.NewTree()
	initRouter()
}

// EffectiveTotal returns the maximum total ugnot claimable by the recipient
// (VestedAtCancel if canceled, otherwise Schedule.Total).
func (s *Stream) EffectiveTotal() int64 {
	if s.Canceled {
		return s.VestedAtCancel
	}
	return s.Schedule.Total
}

// VestedAt returns the cumulative ugnot vested at timestamp `now`, freezing
// permanently at VestedAtCancel once a stream is canceled.
func (s *Stream) VestedAt(now int64) int64 {
	if s.Canceled {
		return s.VestedAtCancel
	}
	return s.Schedule.VestedAt(now)
}

// ClaimableAt returns the exact ugnot withdrawable by the recipient at `now`.
func (s *Stream) ClaimableAt(now int64) int64 {
	v := s.VestedAt(now)
	if v <= s.Withdrawn {
		return 0
	}
	return v - s.Withdrawn
}

// RemainingLockedAt returns the total ugnot still held in the vault for this
// stream (including unclaimed vested coins and unvested coins).
func (s *Stream) RemainingLocked() int64 {
	rem := s.EffectiveTotal() - s.Withdrawn
	if rem < 0 {
		return 0
	}
	return rem
}

// RefundableIfCanceledAt returns how much ugnot would be refunded to the sender
// if Cancel were called at `now`.
func (s *Stream) RefundableIfCanceledAt(now int64) int64 {
	if !s.Cancelable || s.Canceled || now >= s.Schedule.End {
		return 0
	}
	v := s.Schedule.VestedAt(now)
	if v >= s.Schedule.Total {
		return 0
	}
	return s.Schedule.Total - v
}

// StatusAt returns a canonical lifecycle status string at `now`.
func (s *Stream) StatusAt(now int64) string {
	if s.Canceled {
		if s.Withdrawn >= s.VestedAtCancel {
			return "canceled_settled"
		}
		return "canceled_claimable"
	}
	if s.Withdrawn >= s.Schedule.Total {
		return "settled"
	}
	if now < s.Schedule.Start {
		return "scheduled"
	}
	if now >= s.Schedule.End {
		return "completed"
	}
	if s.Schedule.NormalizedCliff() > s.Schedule.Start && now < s.Schedule.NormalizedCliff() {
		return "cliff_locked"
	}
	return "streaming"
}

// TrackedLiability returns the exact sum of ugnot the vault currently owes to
// recipients and active streams: totalDeposited - totalWithdrawn - totalRefunded.
func TrackedLiability() int64 {
	return totalDeposited - totalWithdrawn - totalRefunded
}

// VaultBalance returns the live ugnot balance held by the Hourglass realm.
func VaultBalance() int64 {
	ro := banker.NewReadonlyBanker()
	return ro.GetCoin(realmAddr, DenomUGNOT)
}

// CreateStream locks sent ugnot into a new programmable vesting curve stream.
//
// Parameters:
//   - recipient:      beneficiary gno address (must differ from sender)
//   - startOffsetSec: delay in seconds from now before vesting starts (>= 0)
//   - cliffOffsetSec: delay in seconds after start before first unlock (0 = no cliff)
//   - durationSec:    total stream duration in seconds (> 0)
//   - shape:          "linear" | "stepped" | "backloaded" | "frontloaded"
//   - steps:          number of equal tranches when shape == "stepped" (2..120; ignored otherwise)
//   - cancelable:     true for cancelable payroll, false for irrevocable grant
//   - label:          optional human-readable title (max 80 runes)
func CreateStream(
	cur realm,
	recipient address,
	startOffsetSec int64,
	cliffOffsetSec int64,
	durationSec int64,
	shape string,
	steps int64,
	cancelable bool,
	label string,
) uint64 {
	// Guard against cross-realm phantom-envelope attacks: unsafe.OriginSend()
	// reflects a verified coin receipt at this realm only on direct EOA calls.
	if !cur.Previous().IsUserCall() {
		panic("hourglass: CreateStream must be invoked via direct user call (maketx call)")
	}
	sender := cur.Previous().Address()
	amount := requireSingleUGNOTSend()

	if !recipient.IsValid() {
		panic("hourglass: invalid recipient address")
	}
	if recipient == sender {
		panic("hourglass: sender and recipient must be different addresses")
	}
	if startOffsetSec < 0 || startOffsetSec > MaxStartOffsetSec {
		panic("hourglass: startOffsetSec out of range")
	}
	if durationSec <= 0 || durationSec > MaxDurationSec {
		panic("hourglass: durationSec must be between 1 second and 100 years")
	}
	if cliffOffsetSec < 0 || cliffOffsetSec > durationSec {
		panic("hourglass: cliffOffsetSec must be between 0 and durationSec")
	}

	parsedShape, err := curves.ParseShape(shape)
	if err != nil {
		panic(err.Error())
	}
	if parsedShape != curves.ShapeStepped {
		steps = 0
	}

	cleanLabel := strings.TrimSpace(label)
	if len([]rune(cleanLabel)) > MaxLabelRunes {
		panic("hourglass: label exceeds 80 characters")
	}
	if cleanLabel == "" {
		cleanLabel = curves.ShapeLabel(parsedShape, steps) + " Stream"
	}

	now := time.Now().Unix()
	start := now + startOffsetSec
	cliff := start + cliffOffsetSec
	end := start + durationSec

	sched := curves.Schedule{
		Total: amount,
		Start: start,
		Cliff: cliff,
		End:   end,
		Shape: parsedShape,
		Steps: steps,
	}
	if err := sched.Validate(); err != nil {
		panic(err.Error())
	}
	if totalDeposited > math.MaxInt64-amount {
		panic("hourglass: total deposit overflow")
	}

	sid := nextID.Next()
	id := uint64(sid)
	idKey := sid.String()

	stream := &Stream{
		ID:         id,
		Sender:     sender,
		Recipient:  recipient,
		Label:      cleanLabel,
		Schedule:   sched,
		Cancelable: cancelable,
		CreatedAt:  now,
	}

	streams.Set(idKey, stream)
	bySender.Set(indexKey(sender, idKey), id)
	byRecipient.Set(indexKey(recipient, idKey), id)

	totalDeposited += amount
	totalStreams++
	activeCount++

	chain.Emit(
		"StreamCreated",
		"id", strconv.FormatUint(id, 10),
		"sender", sender.String(),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(amount, 10),
		"shape", string(parsedShape),
		"steps", strconv.FormatInt(steps, 10),
		"start", strconv.FormatInt(start, 10),
		"cliff", strconv.FormatInt(cliff, 10),
		"end", strconv.FormatInt(end, 10),
		"cancelable", strconv.FormatBool(cancelable),
	)

	return id
}

// Withdraw transfers all currently claimable ugnot for stream `id` to its recipient.
func Withdraw(cur realm, id uint64) int64 {
	caller := cur.Previous().Address()
	s := mustGetStream(id)

	if caller != s.Recipient {
		panic("hourglass: only the stream recipient can withdraw")
	}

	now := time.Now().Unix()
	claimable := s.ClaimableAt(now)
	if claimable <= 0 {
		panic("hourglass: nothing claimable yet")
	}

	// Checks-Effects-Interactions: update accounting before coin transfer.
	s.Withdrawn += claimable
	totalWithdrawn += claimable
	if !s.Settled && s.Withdrawn >= s.EffectiveTotal() {
		s.Settled = true
		activeCount--
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), s.Recipient, chain.Coins{{Denom: DenomUGNOT, Amount: claimable}})

	chain.Emit(
		"StreamWithdrawn",
		"id", strconv.FormatUint(id, 10),
		"recipient", s.Recipient.String(),
		"amount", strconv.FormatInt(claimable, 10),
		"total_withdrawn", strconv.FormatInt(s.Withdrawn, 10),
	)

	return claimable
}

// Cancel terminates a cancelable stream before completion.
//
// Pull-over-push safety:
//   - All ugnot already vested up to now remains locked in the vault for the
//     recipient to withdraw at any time.
//   - Only the strictly unvested remainder (Total - VestedAt(now)) is refunded
//     immediately to the sender.
func Cancel(cur realm, id uint64) (vestedLocked int64, refunded int64) {
	caller := cur.Previous().Address()
	s := mustGetStream(id)

	if caller != s.Sender {
		panic("hourglass: only the stream sender can cancel")
	}
	if !s.Cancelable {
		panic("hourglass: stream is irrevocable and cannot be canceled")
	}
	if s.Canceled {
		panic("hourglass: stream is already canceled")
	}

	now := time.Now().Unix()
	if now >= s.Schedule.End {
		panic("hourglass: stream has already fully vested")
	}

	vested := s.Schedule.VestedAt(now)
	if vested < s.Withdrawn {
		// Defensive invariant guard (should never occur due to monotonicity).
		vested = s.Withdrawn
	}
	refund := s.Schedule.Total - vested

	s.Canceled = true
	s.CanceledAt = now
	s.VestedAtCancel = vested
	totalRefunded += refund

	if !s.Settled && s.Withdrawn >= s.VestedAtCancel {
		s.Settled = true
		activeCount--
	}

	if refund > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), s.Sender, chain.Coins{{Denom: DenomUGNOT, Amount: refund}})
	}

	chain.Emit(
		"StreamCanceled",
		"id", strconv.FormatUint(id, 10),
		"sender", s.Sender.String(),
		"recipient", s.Recipient.String(),
		"vested_locked", strconv.FormatInt(vested, 10),
		"refunded", strconv.FormatInt(refund, 10),
		"canceled_at", strconv.FormatInt(now, 10),
	)

	return vested, refund
}

// TransferRecipient transfers claim ownership of an unsettled stream to a new address.
func TransferRecipient(cur realm, id uint64, newRecipient address) {
	caller := cur.Previous().Address()
	s := mustGetStream(id)

	if caller != s.Recipient {
		panic("hourglass: only the current recipient can transfer ownership")
	}
	if !newRecipient.IsValid() {
		panic("hourglass: invalid new recipient address")
	}
	if newRecipient == s.Recipient {
		panic("hourglass: new recipient matches current recipient")
	}
	if newRecipient == s.Sender {
		panic("hourglass: cannot transfer recipient to stream sender")
	}
	if s.Settled || s.Withdrawn >= s.EffectiveTotal() {
		panic("hourglass: cannot transfer a fully settled stream")
	}

	idKey := streamKey(id)
	oldRecipient := s.Recipient
	byRecipient.Remove(indexKey(oldRecipient, idKey))
	s.Recipient = newRecipient
	byRecipient.Set(indexKey(newRecipient, idKey), id)

	chain.Emit(
		"StreamTransferred",
		"id", strconv.FormatUint(id, 10),
		"from", oldRecipient.String(),
		"to", newRecipient.String(),
	)
}

// TopUp allows the sender to add extra ugnot to an active, uncanceled stream
// before its end time. Because VestedAt scales monotonically with Total, all
// prior withdrawals remain strictly <= VestedAt(now) and zero funds are lost.
func TopUp(cur realm, id uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("hourglass: TopUp must be invoked via direct user call (maketx call)")
	}
	caller := cur.Previous().Address()
	s := mustGetStream(id)

	if caller != s.Sender {
		panic("hourglass: only the stream sender can top up")
	}
	if s.Canceled {
		panic("hourglass: cannot top up a canceled stream")
	}
	now := time.Now().Unix()
	if now >= s.Schedule.End {
		panic("hourglass: cannot top up a completed stream")
	}

	extra := requireSingleUGNOTSend()
	if s.Schedule.Total > math.MaxInt64-extra || totalDeposited > math.MaxInt64-extra {
		panic("hourglass: top-up amount overflow")
	}

	s.Schedule.Total += extra
	totalDeposited += extra

	chain.Emit(
		"StreamToppedUp",
		"id", strconv.FormatUint(id, 10),
		"sender", caller.String(),
		"added", strconv.FormatInt(extra, 10),
		"new_total", strconv.FormatInt(s.Schedule.Total, 10),
	)

	return s.Schedule.Total
}

func requireSingleUGNOTSend() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic("hourglass: must attach ugnot with -send")
	}
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT {
		panic("hourglass: only native ugnot deposits are accepted")
	}
	if sent[0].Amount <= 0 {
		panic("hourglass: deposit amount must be positive")
	}
	return sent[0].Amount
}

func streamKey(id uint64) string {
	sid := seqid.ID(id)
	return sid.String()
}

func getStream(id uint64) (*Stream, bool) {
	if id == 0 {
		return nil, false
	}
	s, ok := streams.Get(streamKey(id)).(*Stream)
	return s, ok
}

func mustGetStream(id uint64) *Stream {
	s, ok := getStream(id)
	if !ok {
		panic(ufmt.Sprintf("hourglass: stream #%d not found", id))
	}
	return s
}

func indexKey(addr address, idKey string) string {
	return addr.String() + "/" + idKey
}

func runtimeInfo() (height int64, now int64) {
	return runtime.ChainHeight(), time.Now().Unix()
}
