package vaultflow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom              = "ugnot"
	MaxBps       int64 = 10000
	MaxTitleLen        = 120
	MaxDescLen         = 500
	MaxReasonLen       = 300
	MaxMilestones      = 20
	MaxSplitRecs       = 20
	MaxDeadline  int64 = 3650
)

const (
	MilestoneFunded    = "Funded"
	MilestoneSubmitted = "Submitted"
	MilestoneReleased  = "Released"
	MilestoneDisputed  = "Disputed"
	MilestoneRefunded  = "Refunded"
)

type Milestone struct {
	Label    string
	Amount   int64
	Status   string
	Released bool
}

type Escrow struct {
	ID            int64
	Title         string
	Description   string
	Client        address
	Recipient     address
	Arbiter       address
	Total         int64
	Released      int64
	Refunded      int64
	DeadlineUnix  int64
	Disputed      bool
	DisputeReason string
	Resolved      bool
	Cancelled     bool
	Milestones    []*Milestone
}

type SplitRecipient struct {
	Address address
	Bps     int64
}

type RevenueSplit struct {
	ID               int64
	Title            string
	Creator          address
	Recipients       []*SplitRecipient
	TotalDistributed int64
	TxCount          int64
}

var (
	escrows           = avl.NewTree()
	splits            = avl.NewTree()
	nextEscrowID      int64
	nextSplitID       int64
	totalVolumeUgnot  int64
	totalLockedUgnot  int64
	completedEscrows  int64
	activeEscrows     int64
	totalTransactions int64
)

func CreateEscrow(
	cur realm,
	recipient address,
	arbiter address,
	title string,
	description string,
	deadlineDays int64,
	milestoneLabels string,
	milestoneAmounts string,
) int64 {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("vaultflow: must be called directly by a user")
	}

	caller := cur.Previous().Address()
	if !recipient.IsValid() || recipient == "" {
		panic("vaultflow: invalid recipient address")
	}
	if recipient == caller {
		panic("vaultflow: recipient cannot be the client")
	}
	if arbiter != "" {
		if !arbiter.IsValid() {
			panic("vaultflow: invalid arbiter address")
		}
		if arbiter == caller || arbiter == recipient {
			panic("vaultflow: arbiter must be an independent third party")
		}
	}

	title = strings.TrimSpace(title)
	if title == "" {
		panic("vaultflow: title cannot be empty")
	}
	if len(title) > MaxTitleLen {
		panic("vaultflow: title exceeds maximum length")
	}
	description = strings.TrimSpace(description)
	if len(description) > MaxDescLen {
		panic("vaultflow: description exceeds maximum length")
	}

	labels := parseMilestoneLabels(milestoneLabels)
	amtStrs := strings.Split(milestoneAmounts, ",")
	if len(labels) == 0 || len(labels) > MaxMilestones || len(labels) != len(amtStrs) {
		panic("vaultflow: milestone labels and amounts must match (1-20 milestones)")
	}

	milestones := make([]*Milestone, 0, len(labels))
	var expectedTotal int64
	for i := range labels {
		lbl := strings.TrimSpace(labels[i])
		if lbl == "" {
			panic("vaultflow: milestone label cannot be empty")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(amtStrs[i]), 10, 64)
		if err != nil || amt <= 0 {
			panic("vaultflow: milestone amount must be a positive integer")
		}
		if expectedTotal+amt < expectedTotal {
			panic("vaultflow: integer overflow in total amount")
		}
		expectedTotal += amt
		milestones = append(milestones, &Milestone{
			Label:    lbl,
			Amount:   amt,
			Status:   MilestoneFunded,
			Released: false,
		})
	}

	if expectedTotal <= 0 {
		panic("vaultflow: total escrow amount must be positive")
	}

	sent := unsafe.OriginSend()
	funded := sent.AmountOf(Denom)
	if funded < expectedTotal {
		panic(ufmt.Sprintf("vaultflow: insufficient ugnot sent (got %d, need %d)", funded, expectedTotal))
	}

	if deadlineDays < 0 || deadlineDays > MaxDeadline {
		panic("vaultflow: deadlineDays must be between 0 and 3650")
	}

	var deadlineUnix int64
	if deadlineDays > 0 {
		deadlineUnix = time.Now().Unix() + (deadlineDays * 86400)
	}

	nextEscrowID++
	e := &Escrow{
		ID:           nextEscrowID,
		Title:        title,
		Description:  description,
		Client:       caller,
		Recipient:    recipient,
		Arbiter:      arbiter,
		Total:        expectedTotal,
		DeadlineUnix: deadlineUnix,
		Milestones:   milestones,
	}

	escrows.Set(formatID(e.ID), e)
	totalVolumeUgnot += expectedTotal
	totalLockedUgnot += expectedTotal
	activeEscrows++
	totalTransactions++

	if funded > expectedTotal {
		excess := funded - expectedTotal
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: Denom, Amount: excess}})
	}

	return e.ID
}

func SubmitMilestone(cur realm, escrowID int64, milestoneIndex int) {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Recipient {
		panic("vaultflow: only recipient can submit milestone")
	}
	if e.Cancelled || e.Disputed || e.Resolved {
		panic("vaultflow: escrow is closed or disputed")
	}
	if milestoneIndex < 0 || milestoneIndex >= len(e.Milestones) {
		panic("vaultflow: milestone index out of range")
	}
	m := e.Milestones[milestoneIndex]
	if m.Released {
		panic("vaultflow: milestone already released")
	}
	if m.Status != MilestoneFunded {
		panic("vaultflow: milestone already submitted or not in Funded state")
	}
	m.Status = MilestoneSubmitted
	totalTransactions++
}

func ReleaseMilestone(cur realm, escrowID int64, milestoneIndex int) {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Client {
		panic("vaultflow: only the escrow client can release milestones")
	}
	if e.Cancelled || e.Disputed || e.Resolved {
		panic("vaultflow: escrow is closed or under dispute")
	}
	if milestoneIndex < 0 || milestoneIndex >= len(e.Milestones) {
		panic("vaultflow: milestone index out of range")
	}

	m := e.Milestones[milestoneIndex]
	if m.Released {
		panic("vaultflow: milestone already released")
	}
	if m.Status != MilestoneFunded && m.Status != MilestoneSubmitted {
		panic("vaultflow: milestone is not releasable in its current state")
	}

	m.Released = true
	m.Status = MilestoneReleased
	e.Released += m.Amount
	totalLockedUgnot -= m.Amount
	totalTransactions++

	if e.Released == e.Total {
		activeEscrows--
		completedEscrows++
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), e.Recipient, chain.Coins{{Denom: Denom, Amount: m.Amount}})
}

func RaiseDispute(cur realm, escrowID int64, reason string) {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Client && caller != e.Recipient {
		panic("vaultflow: only client or recipient can raise a dispute")
	}
	if e.Arbiter == "" {
		panic("vaultflow: no arbiter configured for this escrow")
	}
	if e.Cancelled || e.Resolved || e.Released == e.Total {
		panic("vaultflow: escrow already settled")
	}
	if e.Disputed {
		panic("vaultflow: escrow is already disputed")
	}

	reason = strings.TrimSpace(reason)
	if reason == "" {
		panic("vaultflow: dispute reason cannot be empty")
	}
	if len(reason) > MaxReasonLen {
		panic("vaultflow: dispute reason exceeds maximum length")
	}

	e.Disputed = true
	e.DisputeReason = reason
	for _, m := range e.Milestones {
		if !m.Released {
			m.Status = MilestoneDisputed
		}
	}
	totalTransactions++
}

func ResolveDispute(cur realm, escrowID int64, recipientBps int64) {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Arbiter {
		panic("vaultflow: only the assigned arbiter can resolve disputes")
	}
	if !e.Disputed || e.Resolved {
		panic("vaultflow: escrow is not in an open dispute")
	}
	if recipientBps < 0 || recipientBps > MaxBps {
		panic("vaultflow: recipientBps must be between 0 and 10000")
	}

	remaining := e.Total - e.Released
	if remaining <= 0 {
		panic("vaultflow: no remaining funds to resolve")
	}

	toRecipient := mulDivBps(remaining, recipientBps)
	toClient := remaining - toRecipient

	e.Disputed = false
	e.Resolved = true
	e.Released += toRecipient
	e.Refunded += toClient
	totalLockedUgnot -= remaining
	activeEscrows--
	if recipientBps == MaxBps && e.Released == e.Total {
		completedEscrows++
	}
	totalTransactions++

	for _, m := range e.Milestones {
		if !m.Released {
			if recipientBps == MaxBps {
				m.Released = true
				m.Status = MilestoneReleased
			} else {
				m.Status = MilestoneRefunded
			}
		}
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if toRecipient > 0 {
		b.SendCoins(realmAddr, e.Recipient, chain.Coins{{Denom: Denom, Amount: toRecipient}})
	}
	if toClient > 0 {
		b.SendCoins(realmAddr, e.Client, chain.Coins{{Denom: Denom, Amount: toClient}})
	}
}

func ClaimAfterDeadline(cur realm, escrowID int64) int64 {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Recipient {
		panic("vaultflow: only recipient can claim after deadline")
	}
	if e.DeadlineUnix <= 0 || time.Now().Unix() < e.DeadlineUnix {
		panic("vaultflow: deadline has not passed yet")
	}
	if e.Cancelled || e.Disputed || e.Resolved {
		panic("vaultflow: escrow is closed or disputed")
	}

	remaining := e.Total - e.Released
	if remaining <= 0 {
		panic("vaultflow: nothing remaining to claim")
	}

	for _, m := range e.Milestones {
		if !m.Released {
			m.Released = true
			m.Status = MilestoneReleased
		}
	}
	e.Released = e.Total
	totalLockedUgnot -= remaining
	activeEscrows--
	completedEscrows++
	totalTransactions++

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), e.Recipient, chain.Coins{{Denom: Denom, Amount: remaining}})
	return remaining
}

func CancelAndRefund(cur realm, escrowID int64) int64 {
	runtime.AssertOriginCall()

	e := mustGetEscrow(escrowID)
	caller := cur.Previous().Address()
	if caller != e.Client {
		panic("vaultflow: only the escrow client can cancel")
	}
	if e.Cancelled || e.Disputed || e.Resolved {
		panic("vaultflow: escrow is already closed or disputed")
	}

	remaining := e.Total - e.Released
	if remaining <= 0 {
		panic("vaultflow: no funds remaining to refund")
	}

	e.Cancelled = true
	e.Refunded = remaining
	totalLockedUgnot -= remaining
	activeEscrows--
	totalTransactions++

	for _, m := range e.Milestones {
		if !m.Released {
			m.Status = MilestoneRefunded
		}
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), e.Client, chain.Coins{{Denom: Denom, Amount: remaining}})
	return remaining
}

func CreateSplit(cur realm, title string, recipientsCSV string, bpsCSV string) int64 {
	runtime.AssertOriginCall()

	title = strings.TrimSpace(title)
	if title == "" {
		panic("vaultflow: split title cannot be empty")
	}
	if len(title) > MaxTitleLen {
		panic("vaultflow: split title exceeds maximum length")
	}

	addrStrs := strings.Split(recipientsCSV, ",")
	bpsStrs := strings.Split(bpsCSV, ",")
	if len(addrStrs) < 2 || len(addrStrs) > MaxSplitRecs || len(addrStrs) != len(bpsStrs) {
		panic("vaultflow: provide 2-20 recipients with matching basis points")
	}

	recs := make([]*SplitRecipient, 0, len(addrStrs))
	seen := make(map[string]bool, len(addrStrs))
	var sumBps int64
	for i := range addrStrs {
		a := address(strings.TrimSpace(addrStrs[i]))
		if !a.IsValid() || a == "" {
			panic("vaultflow: invalid recipient address in split")
		}
		if seen[string(a)] {
			panic("vaultflow: duplicate recipient address in split")
		}
		seen[string(a)] = true
		bps, err := strconv.ParseInt(strings.TrimSpace(bpsStrs[i]), 10, 64)
		if err != nil || bps <= 0 || bps > MaxBps {
			panic("vaultflow: basis points must be between 1 and 10000")
		}
		if sumBps+bps < sumBps {
			panic("vaultflow: basis points overflow")
		}
		sumBps += bps
		recs = append(recs, &SplitRecipient{Address: a, Bps: bps})
	}

	if sumBps != MaxBps {
		panic(ufmt.Sprintf("vaultflow: basis points must sum to %d (got %d)", MaxBps, sumBps))
	}

	caller := cur.Previous().Address()
	nextSplitID++
	s := &RevenueSplit{
		ID:         nextSplitID,
		Title:      title,
		Creator:    caller,
		Recipients: recs,
	}
	splits.Set(formatID(s.ID), s)
	totalTransactions++
	return s.ID
}

func DistributeSplit(cur realm, splitID int64) int64 {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("vaultflow: must be called directly by a user")
	}

	s := mustGetSplit(splitID)
	sent := unsafe.OriginSend()
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic("vaultflow: must send positive ugnot to distribute")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()

	var distributed int64
	payouts := make([]int64, len(s.Recipients))
	for i, r := range s.Recipients {
		share := mulDivBps(amount, r.Bps)
		payouts[i] = share
		distributed += share
	}

	if remainder := amount - distributed; remainder > 0 {
		payouts[0] += remainder
	}

	for i, r := range s.Recipients {
		if payouts[i] > 0 {
			b.SendCoins(realmAddr, r.Address, chain.Coins{{Denom: Denom, Amount: payouts[i]}})
		}
	}

	s.TotalDistributed += amount
	s.TxCount++
	totalVolumeUgnot += amount
	totalTransactions++
	return amount
}

func GetStats() string {
	return ufmt.Sprintf(
		"escrows=%d|active=%d|completed=%d|splits=%d|volume_ugnot=%d|locked_ugnot=%d|txs=%d",
		nextEscrowID, activeEscrows, completedEscrows, nextSplitID, totalVolumeUgnot, totalLockedUgnot, totalTransactions,
	)
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# VaultFlow 2.0 — On-Chain Escrow & Revenue Splitter (GNOT)\n\n")
	sb.WriteString(ufmt.Sprintf("STATS:%s\n\n", GetStats()))

	sb.WriteString("## Escrows\n\n")
	if escrows.Size() == 0 {
		sb.WriteString("_No escrows created yet._\n\n")
	} else {
		sb.WriteString("| ID | Title | Client | Recipient | Arbiter | Released / Total (ugnot) | Status |\n")
		sb.WriteString("|---|---|---|---|---|---|---|\n")
		escrows.Iterate("", "", func(key string, value any) bool {
			e := value.(*Escrow)
			status := "Active"
			if e.Disputed {
				status = "Disputed"
			} else if e.Resolved {
				status = "Resolved"
			} else if e.Cancelled {
				status = "Refunded"
			} else if e.Released == e.Total {
				status = "Completed"
			}
			sb.WriteString(ufmt.Sprintf("| #%d | %s | `%s` | `%s` | `%s` | %d / %d | %s |\n",
				e.ID, sanitizeCell(e.Title), e.Client, e.Recipient, e.Arbiter, e.Released, e.Total, status))
			return false
		})
		sb.WriteString("\n")

		sb.WriteString("## Escrow Metadata\n\n")
		sb.WriteString("| Escrow ID | Deadline Unix | Description | Dispute Reason |\n")
		sb.WriteString("|---|---|---|---|\n")
		escrows.Iterate("", "", func(key string, value any) bool {
			e := value.(*Escrow)
			sb.WriteString(ufmt.Sprintf("| #%d | %d | %s | %s |\n",
				e.ID, e.DeadlineUnix, sanitizeCell(e.Description), sanitizeCell(e.DisputeReason)))
			return false
		})
		sb.WriteString("\n")

		sb.WriteString("## Escrow Milestones\n\n")
		sb.WriteString("| Escrow ID | Index | Label | Amount (ugnot) | Status |\n")
		sb.WriteString("|---|---|---|---|---|\n")
		escrows.Iterate("", "", func(key string, value any) bool {
			e := value.(*Escrow)
			for idx, m := range e.Milestones {
				sb.WriteString(ufmt.Sprintf("| #%d | %d | %s | %d | %s |\n",
					e.ID, idx, sanitizeCell(m.Label), m.Amount, m.Status))
			}
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Revenue Splits\n\n")
	if splits.Size() == 0 {
		sb.WriteString("_No revenue splits created yet._\n")
	} else {
		sb.WriteString("| ID | Title | Recipients | Distributed (ugnot) | Tx Count |\n")
		sb.WriteString("|---|---|---|---|---|\n")
		splits.Iterate("", "", func(key string, value any) bool {
			s := value.(*RevenueSplit)
			sb.WriteString(ufmt.Sprintf("| #%d | %s | %d | %d | %d |\n",
				s.ID, sanitizeCell(s.Title), len(s.Recipients), s.TotalDistributed, s.TxCount))
			return false
		})
		sb.WriteString("\n")

		sb.WriteString("## Split Recipients\n\n")
		sb.WriteString("| Split ID | Recipient | Basis Points |\n")
		sb.WriteString("|---|---|---|\n")
		splits.Iterate("", "", func(key string, value any) bool {
			s := value.(*RevenueSplit)
			for _, r := range s.Recipients {
				sb.WriteString(ufmt.Sprintf("| #%d | `%s` | %d |\n",
					s.ID, r.Address, r.Bps))
			}
			return false
		})
	}
	return sb.String()
}

func mulDivBps(amount int64, bps int64) int64 {
	if amount <= 0 || bps <= 0 {
		return 0
	}
	q := amount / MaxBps
	r := amount % MaxBps
	return (q * bps) + ((r * bps) / MaxBps)
}

func parseMilestoneLabels(raw string) []string {
	if strings.HasPrefix(raw, "v2:") {
		body := strings.TrimPrefix(raw, "v2:")
		return strings.Split(body, "\n")
	}
	return strings.Split(raw, ",")
}

func sanitizeCell(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	return strings.TrimSpace(s)
}

func mustGetEscrow(id int64) *Escrow {
	v := escrows.Get(formatID(id))
	if v == nil {
		panic("vaultflow: escrow not found")
	}
	return v.(*Escrow)
}

func mustGetSplit(id int64) *RevenueSplit {
	v := splits.Get(formatID(id))
	if v == nil {
		panic("vaultflow: split not found")
	}
	return v.(*RevenueSplit)
}

func formatID(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
