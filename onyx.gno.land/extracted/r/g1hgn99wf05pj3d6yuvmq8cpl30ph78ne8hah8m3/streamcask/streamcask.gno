// Package streamcask implements a native ugnot per-second payment streaming,
// cliff vesting, stepped milestone, and atomic prorated payroll protocol on Gno.land.
//
// Security Properties (Gno v1.8 / Onyx-1):
//   - Anti-phishing caller auth: strictly uses cur.Previous().Address() (never OriginCaller).
//   - Anti-phantom-send deposit guard: requires cur.Previous().IsUserCall() + single-denom
//     ugnot envelope check + explicit vault solvency check (vaultBalance >= vaultLiability + deposit).
//   - Zero-dust cancel conservation: withdrawn + recipientPayout + senderRefund == deposit.
//   - Checks-Effects-Interactions: state and vaultLiability update before banker.SendCoins.
package streamcask

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/streammath"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// Denom is the native Gno.land coin accepted by StreamCask vaults.
	Denom = "ugnot"
	// MaxTitleLen caps stream title length to prevent storage griefing.
	MaxTitleLen = 120
	// DefaultPageLimit is the default page size for JSON listing getters.
	DefaultPageLimit = 50
	// MaxPageLimit caps JSON page queries to keep gas bounded.
	MaxPageLimit = 100

	realmPath = "gno.land/r/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/streamcask"
)

var (
	nextID         seqid.ID
	streamsByID    avl.Tree // seqid.ID(id).String() -> *Stream
	senderIndex    avl.Tree // "<sender>/<seqid>" -> uint64(id)
	recipientIndex avl.Tree // "<recipient>/<seqid>" -> uint64(id)

	totalStreams        uint64
	activeStreams       uint64
	totalVolumeUgnot    int64
	totalWithdrawnUgnot int64
	totalRefundedUgnot  int64
	vaultLiability      int64
)

// CreateStream locks sent ugnot into a new vesting/streaming cask.
//
// Parameters:
//   - recipient: valid Bech32 address receiving vested ugnot (cannot be sender or realm)
//   - startTime: unix timestamp (seconds) when vesting begins
//   - cliffTime: unix timestamp (seconds) before which 0 ugnot vests; pass 0 to default to startTime
//   - endTime: unix timestamp (seconds) when 100% of deposit is vested (> startTime)
//   - steps: 0 or 1 for continuous per-second linear streaming; >= 2 for discrete equal milestones
//   - cancelable: whether sender may atomically cancel and reclaim unvested ugnot
//   - title: optional short label (<= 120 bytes)
func CreateStream(
	cur realm,
	recipient address,
	startTime int64,
	cliffTime int64,
	endTime int64,
	steps int64,
	cancelable bool,
	title string,
) uint64 {
	// Only direct EOA calls (maketx call) are accepted for native OriginSend deposits:
	// an intermediary code realm could otherwise spend the tx send-envelope elsewhere
	// and trigger a phantom deposit credit against existing vault liquidity.
	if !cur.Previous().IsUserCall() {
		panic("StreamCask: only direct user call (maketx call) accepted")
	}

	sender := cur.Previous().Address()
	realmAddr := cur.Address()
	amount := mustReadUgnotDeposit()

	if !recipient.IsValid() {
		panic("StreamCask: invalid recipient address")
	}
	if recipient == sender {
		panic("StreamCask: recipient cannot equal sender")
	}
	if recipient == realmAddr {
		panic("StreamCask: recipient cannot be vault realm")
	}
	if len(title) > MaxTitleLen {
		panic("StreamCask: title exceeds max length of 120 bytes")
	}

	if cliffTime == 0 {
		cliffTime = startTime
	}
	if msg := streammath.ValidateSchedule(amount, startTime, cliffTime, endTime, steps); msg != "" {
		panic("StreamCask: " + msg)
	}

	// Overflow & solvency guards before mutating state.
	if vaultLiability > math.MaxInt64-amount || totalVolumeUgnot > math.MaxInt64-amount {
		panic("StreamCask: vault accounting overflow")
	}
	vaultBal := banker.NewReadonlyBanker().GetCoin(realmAddr, Denom)
	if vaultBal < vaultLiability+amount {
		panic("StreamCask: vault solvency check failed (deposit not credited)")
	}

	id := uint64(nextID.Next())
	idKey := seqid.ID(id).String()
	now := time.Now().Unix()

	s := &Stream{
		ID:         id,
		Sender:     sender,
		Recipient:  recipient,
		Deposit:    amount,
		StartTime:  startTime,
		CliffTime:  cliffTime,
		EndTime:    endTime,
		Steps:      steps,
		Cancelable: cancelable,
		CreatedAt:  now,
		Title:      strings.TrimSpace(title),
	}

	streamsByID.Set(idKey, s)
	senderIndex.Set(indexKey(sender, idKey), id)
	recipientIndex.Set(indexKey(recipient, idKey), id)

	totalStreams++
	activeStreams++
	totalVolumeUgnot += amount
	vaultLiability += amount

	chain.Emit(
		"StreamCreated",
		"id", strconv.FormatUint(id, 10),
		"sender", string(sender),
		"recipient", string(recipient),
		"deposit", strconv.FormatInt(amount, 10),
		"start", strconv.FormatInt(startTime, 10),
		"cliff", strconv.FormatInt(cliffTime, 10),
		"end", strconv.FormatInt(endTime, 10),
		"steps", strconv.FormatInt(steps, 10),
		"cancelable", strconv.FormatBool(cancelable),
	)

	return id
}

// Withdraw claims vested ugnot to the stream's recipient.
// Pass amount == 0 to withdraw the entire currently withdrawable balance.
func Withdraw(cur realm, streamID uint64, amount int64) int64 {
	s := mustGetStream(streamID)
	caller := cur.Previous().Address()
	if caller != s.Recipient {
		panic("StreamCask: only recipient may withdraw")
	}
	if s.Canceled {
		panic("StreamCask: stream is canceled")
	}
	if s.Completed {
		panic("StreamCask: stream is already fully withdrawn")
	}
	if amount < 0 {
		panic("StreamCask: withdraw amount cannot be negative")
	}

	now := time.Now().Unix()
	avail := s.WithdrawableAt(now)
	if avail <= 0 {
		panic("StreamCask: nothing withdrawable yet")
	}

	payout := amount
	if payout == 0 {
		payout = avail
	} else if payout > avail {
		panic("StreamCask: requested amount exceeds withdrawable balance")
	}

	// Checks-Effects-Interactions: commit state updates before external coin transfer.
	s.Withdrawn += payout
	vaultLiability -= payout
	totalWithdrawnUgnot += payout
	if s.Withdrawn == s.Deposit {
		s.Completed = true
		activeStreams--
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), s.Recipient, chain.NewCoins(chain.NewCoin(Denom, payout)))

	chain.Emit(
		"StreamWithdrawn",
		"id", strconv.FormatUint(s.ID, 10),
		"recipient", string(s.Recipient),
		"amount", strconv.FormatInt(payout, 10),
		"totalWithdrawn", strconv.FormatInt(s.Withdrawn, 10),
	)

	return payout
}

// Cancel terminates a cancelable active stream with exact zero-dust settlement:
// all unwithdrawn vested ugnot is paid immediately to Recipient, and all unvested
// ugnot is refunded atomically to Sender.
func Cancel(cur realm, streamID uint64) (recipientPayout int64, senderRefund int64) {
	s := mustGetStream(streamID)
	caller := cur.Previous().Address()
	if caller != s.Sender {
		panic("StreamCask: only sender may cancel")
	}
	if !s.Cancelable {
		panic("StreamCask: stream is non-cancelable")
	}
	if s.Canceled {
		panic("StreamCask: stream already canceled")
	}
	if s.Completed || s.Withdrawn >= s.Deposit {
		panic("StreamCask: stream already completed")
	}

	now := time.Now().Unix()
	recipientPayout, senderRefund = streammath.SplitOnCancel(
		s.Deposit, s.Withdrawn, s.StartTime, s.CliffTime, s.EndTime, s.Steps, now,
	)

	// Explicit zero-dust conservation invariant check.
	if s.Withdrawn+recipientPayout+senderRefund != s.Deposit {
		panic("StreamCask: zero-dust conservation invariant violated")
	}

	// Checks-Effects-Interactions: finalize state before sending coins.
	s.Canceled = true
	s.CanceledAt = now
	s.Withdrawn += recipientPayout
	s.Refunded = senderRefund
	vaultLiability -= (recipientPayout + senderRefund)
	totalWithdrawnUgnot += recipientPayout
	totalRefundedUgnot += senderRefund
	activeStreams--

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if recipientPayout > 0 {
		b.SendCoins(realmAddr, s.Recipient, chain.NewCoins(chain.NewCoin(Denom, recipientPayout)))
	}
	if senderRefund > 0 {
		b.SendCoins(realmAddr, s.Sender, chain.NewCoins(chain.NewCoin(Denom, senderRefund)))
	}

	chain.Emit(
		"StreamCanceled",
		"id", strconv.FormatUint(s.ID, 10),
		"sender", string(s.Sender),
		"recipient", string(s.Recipient),
		"recipientPayout", strconv.FormatInt(recipientPayout, 10),
		"senderRefund", strconv.FormatInt(senderRefund, 10),
	)

	return recipientPayout, senderRefund
}

// TopUp allows the stream's sender to add additional ugnot to an active,
// uncompleted stream without diluting previously withdrawn funds.
// Restricted strictly to stream.Sender so third-party deposits cannot be
// reclaimed by Sender via Cancel.
func TopUp(cur realm, streamID uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("StreamCask: only direct user call (maketx call) accepted")
	}

	s := mustGetStream(streamID)
	caller := cur.Previous().Address()
	if caller != s.Sender {
		panic("StreamCask: only sender may top up")
	}
	if s.Canceled {
		panic("StreamCask: cannot top up canceled stream")
	}
	if s.Completed || time.Now().Unix() >= s.EndTime {
		panic("StreamCask: cannot top up completed stream")
	}

	added := mustReadUgnotDeposit()
	if s.Deposit > math.MaxInt64-added || vaultLiability > math.MaxInt64-added || totalVolumeUgnot > math.MaxInt64-added {
		panic("StreamCask: top-up amount overflows int64")
	}

	vaultBal := banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
	if vaultBal < vaultLiability+added {
		panic("StreamCask: vault solvency check failed (top-up not credited)")
	}

	s.Deposit += added
	vaultLiability += added
	totalVolumeUgnot += added

	chain.Emit(
		"StreamToppedUp",
		"id", strconv.FormatUint(s.ID, 10),
		"sender", string(s.Sender),
		"added", strconv.FormatInt(added, 10),
		"newDeposit", strconv.FormatInt(s.Deposit, 10),
	)

	return s.Deposit
}

// TransferRecipient delegates withdrawal rights for an active stream to a new
// recipient address, atomically updating the secondary recipientIndex.
func TransferRecipient(cur realm, streamID uint64, newRecipient address) {
	s := mustGetStream(streamID)
	caller := cur.Previous().Address()
	if caller != s.Recipient {
		panic("StreamCask: only current recipient may transfer")
	}
	if s.Canceled {
		panic("StreamCask: cannot transfer canceled stream")
	}
	if s.Completed {
		panic("StreamCask: cannot transfer completed stream")
	}
	if !newRecipient.IsValid() {
		panic("StreamCask: invalid new recipient address")
	}
	if newRecipient == s.Recipient {
		panic("StreamCask: new recipient equals current recipient")
	}
	if newRecipient == s.Sender {
		panic("StreamCask: new recipient cannot equal sender")
	}
	if newRecipient == cur.Address() {
		panic("StreamCask: new recipient cannot be vault realm")
	}

	idKey := seqid.ID(s.ID).String()
	oldRecipient := s.Recipient
	recipientIndex.Remove(indexKey(oldRecipient, idKey))
	s.Recipient = newRecipient
	recipientIndex.Set(indexKey(newRecipient, idKey), s.ID)

	chain.Emit(
		"RecipientTransferred",
		"id", strconv.FormatUint(s.ID, 10),
		"oldRecipient", string(oldRecipient),
		"newRecipient", string(newRecipient),
	)
}

// --- Read-Only Protocol Getters (gnomcp / AI Agent / Web Companion ready) ---

func TotalStreams() uint64       { return totalStreams }
func ActiveStreams() uint64      { return activeStreams }
func TotalVolumeUgnot() int64    { return totalVolumeUgnot }
func VaultLiabilityUgnot() int64 { return vaultLiability }

// VestedOf returns the live vested ugnot for streamID at current block time.
func VestedOf(streamID uint64) int64 {
	return mustGetStream(streamID).VestedAt(time.Now().Unix())
}

// WithdrawableOf returns the live withdrawable ugnot for streamID at current block time.
func WithdrawableOf(streamID uint64) int64 {
	return mustGetStream(streamID).WithdrawableAt(time.Now().Unix())
}

// GetStreamJSON returns a single stream's live state serialized as JSON.
func GetStreamJSON(streamID uint64) string {
	return mustGetStream(streamID).ToJSON(time.Now().Unix())
}

// GetStatsJSON returns protocol-wide TVL, volume, vault balance, and solvency status as JSON.
func GetStatsJSON() string {
	vaultBal := banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPath), Denom)
	solvent := vaultBal >= vaultLiability
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteString(`{"totalStreams":`)
	sb.WriteString(strconv.FormatUint(totalStreams, 10))
	sb.WriteString(`,"activeStreams":`)
	sb.WriteString(strconv.FormatUint(activeStreams, 10))
	sb.WriteString(`,"totalVolumeUgnot":`)
	sb.WriteString(strconv.FormatInt(totalVolumeUgnot, 10))
	sb.WriteString(`,"totalWithdrawnUgnot":`)
	sb.WriteString(strconv.FormatInt(totalWithdrawnUgnot, 10))
	sb.WriteString(`,"totalRefundedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalRefundedUgnot, 10))
	sb.WriteString(`,"vaultLiabilityUgnot":`)
	sb.WriteString(strconv.FormatInt(vaultLiability, 10))
	sb.WriteString(`,"vaultBalanceUgnot":`)
	sb.WriteString(strconv.FormatInt(vaultBal, 10))
	sb.WriteString(`,"solvent":`)
	sb.WriteString(strconv.FormatBool(solvent))
	sb.WriteString(`,"nowUnix":`)
	sb.WriteString(strconv.FormatInt(now, 10))
	sb.WriteByte('}')
	return sb.String()
}

// ListStreamsJSON returns paginated streams (newest first) as a JSON array.
func ListStreamsJSON(offset int, limit int) string {
	offset, limit = normalizePage(offset, limit)
	now := time.Now().Unix()

	var sb strings.Builder
	sb.WriteByte('[')
	first := true
	streamsByID.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		s := v.(*Stream)
		if !first {
			sb.WriteByte(',')
		}
		first = false
		sb.WriteString(s.ToJSON(now))
		return false
	})
	sb.WriteByte(']')
	return sb.String()
}

// ListBySenderJSON returns paginated streams created by `sender` (newest first) via O(log n) index.
func ListBySenderJSON(sender string, offset int, limit int) string {
	return listByIndexJSON(&senderIndex, sender, offset, limit)
}

// ListByRecipientJSON returns paginated streams payable to `recipient` (newest first) via O(log n) index.
func ListByRecipientJSON(recipient string, offset int, limit int) string {
	return listByIndexJSON(&recipientIndex, recipient, offset, limit)
}

// --- Internal Helpers ---

func mustReadUgnotDeposit() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("StreamCask: must send strictly positive ugnot (single denom)")
	}
	return sent[0].Amount
}

func mustGetStream(id uint64) *Stream {
	if id == 0 {
		panic("StreamCask: stream not found")
	}
	raw := streamsByID.Get(seqid.ID(id).String())
	if raw == nil {
		panic("StreamCask: stream not found")
	}
	return raw.(*Stream)
}

func indexKey(addr address, idKey string) string {
	return string(addr) + "/" + idKey
}

func normalizePage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = DefaultPageLimit
	}
	if limit > MaxPageLimit {
		limit = MaxPageLimit
	}
	return offset, limit
}

func listByIndexJSON(idx *avl.Tree, addr string, offset int, limit int) string {
	offset, limit = normalizePage(offset, limit)
	now := time.Now().Unix()
	startKey := addr + "/"
	endKey := addr + "0" // ASCII '0' (0x30) immediately follows '/' (0x2F)

	var sb strings.Builder
	sb.WriteByte('[')
	skipped := 0
	emitted := 0
	idx.ReverseIterate(startKey, endKey, func(_ string, v any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		if emitted >= limit {
			return true
		}
		id := v.(uint64)
		raw := streamsByID.Get(seqid.ID(id).String())
		if raw == nil {
			return false
		}
		if emitted > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(raw.(*Stream).ToJSON(now))
		emitted++
		return false
	})
	sb.WriteByte(']')
	return sb.String()
}
