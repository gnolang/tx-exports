package clauseledger

import (
	"strconv"
	"strings"

	"gno.land/p/g1jnhmghp5g4dj90ru2wzuvd7jcgydfsfptr5805/clauses"
)

// Status represents the lifecycle state of an escrowed legal agreement.
type Status string

const (
	StatusDraft            Status = "DRAFT"
	StatusActive           Status = "ACTIVE"
	StatusDelivered        Status = "DELIVERED"
	StatusCompleted        Status = "COMPLETED"
	StatusDisputed         Status = "DISPUTED"
	StatusResolvedReleased Status = "RESOLVED_RELEASED"
	StatusResolvedRefunded Status = "RESOLVED_REFUNDED"
	StatusCancelled        Status = "CANCELLED"
)

// AuditEntry records an immutable on-chain state transition for an agreement.
type AuditEntry struct {
	Height int64
	Actor  address
	Action string
	Note   string
}

// Agreement is a stateful on-chain legal agreement with deterministic clause
// risk analysis, SHA-256 clause fingerprinting, and native ugnot milestone escrow.
type Agreement struct {
	ID              string
	Title           string
	MilestoneTitle  string
	ClauseText      string
	Client          address
	Counterparty    address
	Arbiter         address
	Status          Status
	EscrowUgnot     int64
	ReleasedUgnot   int64
	RefundedUgnot   int64
	CreatedHeight   int64
	SignedHeight    int64
	DeliveredHeight int64
	SettledHeight   int64
	DeliverableURI  string
	DeliverableNote string
	DisputeReason   string
	ArbiterRuling   string
	Report          clauses.RiskReport
	History         []AuditEntry
}

// LedgerStats summarizes aggregate protocol metrics across all agreements.
type LedgerStats struct {
	TotalAgreements  int
	DraftCount       int
	ActiveCount      int
	DeliveredCount   int
	CompletedCount   int
	DisputedCount    int
	CancelledCount   int
	LockedEscrow     int64
	TotalSettled     int64
	HighRiskCount    int
	AverageRiskScore int
}

// ToJSON serializes an Agreement into deterministic JSON for gnomcp AI agents and RPC clients.
func (a *Agreement) ToJSON() string {
	var b strings.Builder
	b.WriteString(`{"id":"`)
	b.WriteString(clauses.EscapeJSON(a.ID))
	b.WriteString(`","title":"`)
	b.WriteString(clauses.EscapeJSON(a.Title))
	b.WriteString(`","milestone_title":"`)
	b.WriteString(clauses.EscapeJSON(a.MilestoneTitle))
	b.WriteString(`","status":"`)
	b.WriteString(string(a.Status))
	b.WriteString(`","client":"`)
	b.WriteString(a.Client.String())
	b.WriteString(`","counterparty":"`)
	b.WriteString(a.Counterparty.String())
	b.WriteString(`","arbiter":"`)
	b.WriteString(a.Arbiter.String())
	b.WriteString(`","escrow_ugnot":`)
	b.WriteString(strconv.FormatInt(a.EscrowUgnot, 10))
	b.WriteString(`,"released_ugnot":`)
	b.WriteString(strconv.FormatInt(a.ReleasedUgnot, 10))
	b.WriteString(`,"refunded_ugnot":`)
	b.WriteString(strconv.FormatInt(a.RefundedUgnot, 10))
	b.WriteString(`,"created_height":`)
	b.WriteString(strconv.FormatInt(a.CreatedHeight, 10))
	b.WriteString(`,"signed_height":`)
	b.WriteString(strconv.FormatInt(a.SignedHeight, 10))
	b.WriteString(`,"delivered_height":`)
	b.WriteString(strconv.FormatInt(a.DeliveredHeight, 10))
	b.WriteString(`,"settled_height":`)
	b.WriteString(strconv.FormatInt(a.SettledHeight, 10))
	b.WriteString(`,"deliverable_uri":"`)
	b.WriteString(clauses.EscapeJSON(a.DeliverableURI))
	b.WriteString(`","deliverable_note":"`)
	b.WriteString(clauses.EscapeJSON(a.DeliverableNote))
	b.WriteString(`","dispute_reason":"`)
	b.WriteString(clauses.EscapeJSON(a.DisputeReason))
	b.WriteString(`","arbiter_ruling":"`)
	b.WriteString(clauses.EscapeJSON(a.ArbiterRuling))
	b.WriteString(`","risk_report":`)
	b.WriteString(clauses.ReportToJSON(a.Report))
	b.WriteString(`,"history_count":`)
	b.WriteString(strconv.Itoa(len(a.History)))
	b.WriteString(`}`)
	return b.String()
}

// ToJSON serializes LedgerStats into deterministic JSON.
func (s LedgerStats) ToJSON() string {
	var b strings.Builder
	b.WriteString(`{"total_agreements":`)
	b.WriteString(strconv.Itoa(s.TotalAgreements))
	b.WriteString(`,"draft":`)
	b.WriteString(strconv.Itoa(s.DraftCount))
	b.WriteString(`,"active":`)
	b.WriteString(strconv.Itoa(s.ActiveCount))
	b.WriteString(`,"delivered":`)
	b.WriteString(strconv.Itoa(s.DeliveredCount))
	b.WriteString(`,"completed":`)
	b.WriteString(strconv.Itoa(s.CompletedCount))
	b.WriteString(`,"disputed":`)
	b.WriteString(strconv.Itoa(s.DisputedCount))
	b.WriteString(`,"cancelled":`)
	b.WriteString(strconv.Itoa(s.CancelledCount))
	b.WriteString(`,"locked_escrow_ugnot":`)
	b.WriteString(strconv.FormatInt(s.LockedEscrow, 10))
	b.WriteString(`,"total_settled_ugnot":`)
	b.WriteString(strconv.FormatInt(s.TotalSettled, 10))
	b.WriteString(`,"high_risk_count":`)
	b.WriteString(strconv.Itoa(s.HighRiskCount))
	b.WriteString(`,"average_risk_score":`)
	b.WriteString(strconv.Itoa(s.AverageRiskScore))
	b.WriteString(`}`)
	return b.String()
}
