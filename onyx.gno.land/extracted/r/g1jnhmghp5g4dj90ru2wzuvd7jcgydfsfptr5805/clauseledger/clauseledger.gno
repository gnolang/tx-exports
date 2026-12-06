// Package clauseledger implements an on-chain legal agreement registry,
// deterministic clause risk auditor, and native ugnot milestone escrow on Gno.land.
package clauseledger

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauses"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	escrowDenom     = "ugnot"
	maxTitleLen     = 140
	maxMilestoneLen = 160
	maxClauseLen    = 6000
	maxNoteLen      = 600
	maxURILen       = 300
)

var (
	nextID       seqid.ID
	agreements   = avl.NewTree() // seqid string -> *Agreement
	byHumanID    = avl.NewTree() // "CL-0001" -> seqid string
	totalLocked  int64
	totalSettled int64
)

// CreateAgreement registers a new legal agreement on-chain, runs deterministic
// clause risk auditing via p/.../clauses, and optionally locks attached ugnot
// as milestone escrow.
//
// Security invariant (effective-gno.md § Verifying inbound Coin payments):
// Whenever coins are attached via -send, cur.Previous().IsUserCall() MUST hold
// so no intermediate code/ephemeral realm can spoof OriginSend receipt.
func CreateAgreement(
	cur realm,
	title string,
	counterpartyStr string,
	arbiterStr string,
	milestoneTitle string,
	clauseText string,
) string {
	caller := cur.Previous().Address()

	title = strings.TrimSpace(title)
	milestoneTitle = strings.TrimSpace(milestoneTitle)
	clauseText = strings.TrimSpace(clauseText)
	counterpartyStr = strings.TrimSpace(counterpartyStr)
	arbiterStr = strings.TrimSpace(arbiterStr)

	if title == "" || len(title) > maxTitleLen {
		panic("clauseledger: title must be between 1 and 140 characters")
	}
	if milestoneTitle == "" || len(milestoneTitle) > maxMilestoneLen {
		panic("clauseledger: milestone title must be between 1 and 160 characters")
	}
	if clauseText == "" || len(clauseText) > maxClauseLen {
		panic("clauseledger: clause text must be between 1 and 6000 characters")
	}

	counterparty := address(counterpartyStr)
	if !counterparty.IsValid() {
		panic("clauseledger: invalid counterparty address")
	}
	if counterparty == caller {
		panic("clauseledger: counterparty must differ from client")
	}

	var arbiter address
	if arbiterStr != "" {
		arbiter = address(arbiterStr)
		if !arbiter.IsValid() {
			panic("clauseledger: invalid arbiter address")
		}
		if arbiter == caller || arbiter == counterparty {
			panic("clauseledger: arbiter must be an independent third party")
		}
	}

	// Verify optional inbound ugnot escrow deposit.
	var deposit int64
	sent := unsafe.OriginSend()
	if !sent.IsZero() {
		if !cur.Previous().IsUserCall() {
			panic("clauseledger: escrow funding requires a direct user call (EOA)")
		}
		deposit = sent.AmountOf(escrowDenom)
		if len(sent) > 1 || deposit <= 0 {
			panic("clauseledger: only positive ugnot coins may be escrowed")
		}
	}

	idNum := nextID.Next()
	seqKey := idNum.String()
	humanID := formatHumanID(uint64(idNum))
	height := runtime.ChainHeight()
	report := clauses.AnalyzeClause(clauseText)

	agr := &Agreement{
		ID:             humanID,
		Title:          title,
		MilestoneTitle: milestoneTitle,
		ClauseText:     clauseText,
		Client:         caller,
		Counterparty:   counterparty,
		Arbiter:        arbiter,
		Status:         StatusDraft,
		EscrowUgnot:    deposit,
		CreatedHeight:  height,
		Report:         report,
		History: []AuditEntry{
			{
				Height: height,
				Actor:  caller,
				Action: "CREATED",
				Note:   "Risk " + string(report.Grade) + " (" + strconv.Itoa(report.Score) + "/100), escrow " + strconv.FormatInt(deposit, 10) + "ugnot",
			},
		},
	}

	agreements.Set(seqKey, agr)
	byHumanID.Set(humanID, seqKey)
	if deposit > 0 {
		totalLocked += deposit
	}

	chain.Emit(
		"AgreementCreated",
		"id", humanID,
		"client", caller.String(),
		"counterparty", counterparty.String(),
		"risk_score", strconv.Itoa(report.Score),
		"risk_grade", string(report.Grade),
		"digest", report.DigestSHA256,
		"escrow_ugnot", strconv.FormatInt(deposit, 10),
	)

	return humanID
}

// FundEscrow allows the client to lock additional native ugnot into an existing
// DRAFT or ACTIVE agreement.
func FundEscrow(cur realm, id string) int64 {
	// Security pair: enforce direct EOA call before trusting OriginSend().
	if !cur.Previous().IsUserCall() {
		panic("clauseledger: escrow funding requires a direct user call (EOA)")
	}
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Client {
		panic("clauseledger: only the client may fund escrow")
	}
	if agr.Status != StatusDraft && agr.Status != StatusActive {
		panic("clauseledger: escrow can only be funded while DRAFT or ACTIVE")
	}

	sent := unsafe.OriginSend()
	deposit := sent.AmountOf(escrowDenom)
	if sent.IsZero() || len(sent) > 1 || deposit <= 0 {
		panic("clauseledger: attach a positive ugnot amount via -send")
	}

	height := runtime.ChainHeight()
	agr.EscrowUgnot += deposit
	totalLocked += deposit
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "FUNDED",
		Note:   "+" + strconv.FormatInt(deposit, 10) + "ugnot (total " + strconv.FormatInt(agr.EscrowUgnot, 10) + "ugnot)",
	})

	chain.Emit(
		"EscrowFunded",
		"id", agr.ID,
		"client", caller.String(),
		"added_ugnot", strconv.FormatInt(deposit, 10),
		"total_escrow_ugnot", strconv.FormatInt(agr.EscrowUgnot, 10),
	)

	return agr.EscrowUgnot
}

// SignAgreement lets the designated counterparty countersign the exact on-chain
// SHA-256 clause digest, transitioning the agreement from DRAFT to ACTIVE.
func SignAgreement(cur realm, id string, expectedDigest string) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Counterparty {
		panic("clauseledger: only the designated counterparty may sign")
	}
	if agr.Status != StatusDraft {
		panic("clauseledger: agreement must be in DRAFT status to sign")
	}
	expectedDigest = strings.TrimSpace(expectedDigest)
	if expectedDigest != "" && expectedDigest != agr.Report.DigestSHA256 {
		panic("clauseledger: clause SHA-256 digest mismatch")
	}

	height := runtime.ChainHeight()
	agr.Status = StatusActive
	agr.SignedHeight = height
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "SIGNED",
		Note:   "Countersigned digest " + shortDigest(agr.Report.DigestSHA256),
	})

	chain.Emit(
		"AgreementSigned",
		"id", agr.ID,
		"counterparty", caller.String(),
		"digest", agr.Report.DigestSHA256,
	)
}

// SubmitDeliverable lets the counterparty submit milestone evidence and move
// the agreement from ACTIVE to DELIVERED.
func SubmitDeliverable(cur realm, id string, evidenceURI string, summary string) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Counterparty {
		panic("clauseledger: only the counterparty may submit deliverables")
	}
	if agr.Status != StatusActive {
		panic("clauseledger: agreement must be ACTIVE to submit deliverable")
	}

	evidenceURI = strings.TrimSpace(evidenceURI)
	summary = strings.TrimSpace(summary)
	if evidenceURI == "" || len(evidenceURI) > maxURILen {
		panic("clauseledger: evidence URI must be 1..300 characters")
	}
	if summary == "" || len(summary) > maxNoteLen {
		panic("clauseledger: deliverable summary must be 1..600 characters")
	}

	height := runtime.ChainHeight()
	agr.Status = StatusDelivered
	agr.DeliveredHeight = height
	agr.DeliverableURI = evidenceURI
	agr.DeliverableNote = summary
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "DELIVERED",
		Note:   summary,
	})

	chain.Emit(
		"DeliverableSubmitted",
		"id", agr.ID,
		"counterparty", caller.String(),
		"uri", evidenceURI,
	)
}

// ReleaseEscrow lets the client approve delivery and release all escrowed ugnot
// to the counterparty. State updates happen before banker.SendCoins (CEI pattern).
func ReleaseEscrow(cur realm, id string) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Client {
		panic("clauseledger: only the client may release escrow directly")
	}
	if agr.Status != StatusDelivered && agr.Status != StatusActive {
		panic("clauseledger: agreement must be ACTIVE or DELIVERED to release")
	}

	payout := agr.EscrowUgnot
	height := runtime.ChainHeight()

	// Effects first (Checks-Effects-Interactions).
	agr.Status = StatusCompleted
	agr.EscrowUgnot = 0
	agr.ReleasedUgnot += payout
	agr.SettledHeight = height
	if payout > 0 {
		totalLocked -= payout
		totalSettled += payout
	}
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "RELEASED",
		Note:   "Released " + strconv.FormatInt(payout, 10) + "ugnot to counterparty",
	})

	// Interaction: transfer escrowed coins out of realm balance.
	if payout > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), agr.Counterparty, chain.NewCoins(chain.NewCoin(escrowDenom, payout)))
	}

	chain.Emit(
		"EscrowReleased",
		"id", agr.ID,
		"to", agr.Counterparty.String(),
		"amount_ugnot", strconv.FormatInt(payout, 10),
	)
}

// RaiseDispute freezes an ACTIVE or DELIVERED agreement for neutral arbiter review.
func RaiseDispute(cur realm, id string, reason string) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Client && caller != agr.Counterparty {
		panic("clauseledger: only client or counterparty may raise a dispute")
	}
	if agr.Arbiter == "" {
		panic("clauseledger: no neutral arbiter configured for this agreement")
	}
	if agr.Status != StatusActive && agr.Status != StatusDelivered {
		panic("clauseledger: only ACTIVE or DELIVERED agreements can be disputed")
	}

	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > maxNoteLen {
		panic("clauseledger: dispute reason must be 1..600 characters")
	}

	height := runtime.ChainHeight()
	agr.Status = StatusDisputed
	agr.DisputeReason = reason
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "DISPUTED",
		Note:   reason,
	})

	chain.Emit(
		"DisputeRaised",
		"id", agr.ID,
		"by", caller.String(),
		"arbiter", agr.Arbiter.String(),
	)
}

// ResolveDispute lets the designated independent arbiter settle a DISPUTED
// agreement by releasing escrow to the counterparty or refunding the client.
func ResolveDispute(cur realm, id string, ruling string, releaseToCounterparty bool) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if agr.Arbiter == "" || caller != agr.Arbiter {
		panic("clauseledger: only the designated arbiter may resolve a dispute")
	}
	if agr.Status != StatusDisputed {
		panic("clauseledger: agreement is not in DISPUTED status")
	}

	ruling = strings.TrimSpace(ruling)
	if ruling == "" || len(ruling) > maxNoteLen {
		panic("clauseledger: arbiter ruling must be 1..600 characters")
	}

	payout := agr.EscrowUgnot
	height := runtime.ChainHeight()
	var recipient address

	// Effects before transfer.
	agr.EscrowUgnot = 0
	agr.SettledHeight = height
	agr.ArbiterRuling = ruling
	if payout > 0 {
		totalLocked -= payout
		totalSettled += payout
	}

	if releaseToCounterparty {
		agr.Status = StatusResolvedReleased
		agr.ReleasedUgnot += payout
		recipient = agr.Counterparty
	} else {
		agr.Status = StatusResolvedRefunded
		agr.RefundedUgnot += payout
		recipient = agr.Client
	}

	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "RESOLVED",
		Note:   string(agr.Status) + ": " + ruling,
	})

	if payout > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin(escrowDenom, payout)))
	}

	chain.Emit(
		"DisputeResolved",
		"id", agr.ID,
		"arbiter", caller.String(),
		"recipient", recipient.String(),
		"status", string(agr.Status),
		"amount_ugnot", strconv.FormatInt(payout, 10),
	)
}

// CancelDraft allows the client to cancel an unsigned DRAFT agreement and
// immediately reclaim any escrowed ugnot.
func CancelDraft(cur realm, id string) {
	caller := cur.Previous().Address()
	agr := mustGetAgreement(id)

	if caller != agr.Client {
		panic("clauseledger: only the client may cancel a draft")
	}
	if agr.Status != StatusDraft {
		panic("clauseledger: only unsigned DRAFT agreements may be cancelled")
	}

	refund := agr.EscrowUgnot
	height := runtime.ChainHeight()

	agr.Status = StatusCancelled
	agr.EscrowUgnot = 0
	agr.RefundedUgnot += refund
	agr.SettledHeight = height
	if refund > 0 {
		totalLocked -= refund
	}
	agr.History = append(agr.History, AuditEntry{
		Height: height,
		Actor:  caller,
		Action: "CANCELLED",
		Note:   "Draft cancelled; refunded " + strconv.FormatInt(refund, 10) + "ugnot to client",
	})

	if refund > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), agr.Client, chain.NewCoins(chain.NewCoin(escrowDenom, refund)))
	}

	chain.Emit(
		"DraftCancelled",
		"id", agr.ID,
		"client", caller.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

// AuditPreviewJSON lets callers and AI agents run a stateless on-chain risk
// analysis preview before creating an agreement.
func AuditPreviewJSON(clauseText string) string {
	return clauses.ReportToJSON(clauses.AnalyzeClause(clauseText))
}

// GetAgreementJSON returns deterministic JSON for a single agreement by human ID (e.g. "CL-0001").
// Returns only serialized strings — never exposing mutable internal pointers.
func GetAgreementJSON(id string) string {
	agr := findAgreement(id)
	if agr == nil {
		return `{"error":"agreement not found"}`
	}
	return agr.ToJSON()
}

// StatsJSON returns aggregate protocol statistics as deterministic JSON.
func StatsJSON() string {
	return ComputeStats().ToJSON()
}

// ComputeStats returns a value copy of aggregate ledger metrics.
func ComputeStats() LedgerStats {
	s := LedgerStats{
		TotalAgreements: agreements.Size(),
		LockedEscrow:    totalLocked,
		TotalSettled:    totalSettled,
	}
	if s.TotalAgreements == 0 {
		return s
	}

	sumScore := 0
	agreements.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Agreement)
		sumScore += a.Report.Score
		if a.Report.Grade == clauses.GradeHigh || a.Report.Grade == clauses.GradeCritical {
			s.HighRiskCount++
		}
		switch a.Status {
		case StatusDraft:
			s.DraftCount++
		case StatusActive:
			s.ActiveCount++
		case StatusDelivered:
			s.DeliveredCount++
		case StatusCompleted, StatusResolvedReleased, StatusResolvedRefunded:
			s.CompletedCount++
		case StatusDisputed:
			s.DisputedCount++
		case StatusCancelled:
			s.CancelledCount++
		}
		return false
	})

	s.AverageRiskScore = sumScore / s.TotalAgreements
	return s
}

func findAgreement(id string) *Agreement {
	id = strings.TrimSpace(strings.ToUpper(id))
	seqVal := byHumanID.Get(id)
	if seqVal == nil {
		return nil
	}
	raw := agreements.Get(seqVal.(string))
	if raw == nil {
		return nil
	}
	return raw.(*Agreement)
}

func mustGetAgreement(id string) *Agreement {
	agr := findAgreement(id)
	if agr == nil {
		panic("clauseledger: agreement not found: " + id)
	}
	return agr
}

func formatHumanID(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 4 {
		s = "0" + s
	}
	return "CL-" + s
}

func shortDigest(d string) string {
	if len(d) <= 16 {
		return d
	}
	return d[:16] + "..."
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-6:]
}
