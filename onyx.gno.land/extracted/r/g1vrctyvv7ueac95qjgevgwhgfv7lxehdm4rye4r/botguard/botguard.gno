// Package botguard is the stateful Gno.land Realm for BotGuard.
// Enforces pre-registration, deflated e-process verification gates,
// least-privilege role separation (owner vs botAgent), circuit breakers,
// and an immutable Tombstone Ledger on Onyx testnet (onyx-1).
package botguard

import (
	"strconv"
	"strings"
)

type Status string

const (
	StatusPreRegistered Status = "PRE_REGISTERED"
	StatusVerified      Status = "VERIFIED"
	StatusLive          Status = "LIVE"
	StatusHalted        Status = "HALTED"
	StatusTombstoned    Status = "TOMBSTONED"
)

type StrategyRecord struct {
	ID                 string
	Name               string
	ComparatorHash     string
	DigestSHA256       string
	Status             Status
	TrialsCount        int
	EValueBps          int
	PlaceboDiffBps     int
	ConditionalEdgeBps int
	MaxNotional        int64
	MaxDailyLoss       int64
	AllowedVenue       string
	DailyPnL           int64
	TombstoneReason    string
}

var (
	owner       address
	botAgent    address
	strategies  map[string]*StrategyRecord
	strategyIDs []string
)

func init() {
	strategies = make(map[string]*StrategyRecord)
}

// InitRoles initializes owner (principal) and botAgent (least-privilege executor).
func InitRoles(cur realm, agentAddr address) {
	if owner != "" {
		panic("roles already initialized")
	}
	caller := cur.Previous().Address()
	if caller == "" || agentAddr == "" {
		panic("invalid address")
	}
	owner = caller
	botAgent = agentAddr
}

func assertOwner(cur realm) {
	if owner == "" {
		panic("roles not initialized")
	}
	if cur.Previous().Address() != owner {
		panic("unauthorized: owner only")
	}
}

func assertOwnerOrAgent(cur realm) {
	if owner == "" {
		panic("roles not initialized")
	}
	caller := cur.Previous().Address()
	if caller != owner && caller != botAgent {
		panic("unauthorized: owner or botAgent only")
	}
}

// PreRegister commits a strategy and its baseline comparator hash BEFORE testing.
func PreRegister(cur realm, id, name, comparatorHash, allowedVenue string, maxNotional, maxDailyLoss int64) {
	assertOwner(cur)
	if id == "" || comparatorHash == "" || allowedVenue == "" {
		panic("missing required fields")
	}
	if _, exists := strategies[id]; exists {
		panic("strategy id already exists")
	}
	rec := &StrategyRecord{
		ID:             id,
		Name:           name,
		ComparatorHash: comparatorHash,
		Status:         StatusPreRegistered,
		AllowedVenue:   allowedVenue,
		MaxNotional:    maxNotional,
		MaxDailyLoss:   maxDailyLoss,
	}
	strategies[id] = rec
	strategyIDs = append(strategyIDs, id)
}

// SubmitVerification submits off-chain Bot Linter results.
// Automatically transitions to VERIFIED or TOMBSTONED based on deterministic gates.
func SubmitVerification(
	cur realm,
	id, digest string,
	trials, eValueBps, placeboDiffBps, condEdgeBps int,
	dateShiftOK, paramInvertOK bool,
) string {
	assertOwnerOrAgent(cur)
	rec, ok := strategies[id]
	if !ok {
		panic("strategy not found")
	}
	if rec.Status == StatusTombstoned {
		panic("tombstoned strategy cannot be re-verified")
	}

	if trials < 1 {
		trials = 1
	}
	rec.DigestSHA256 = digest
	rec.TrialsCount = trials
	rec.EValueBps = eValueBps
	rec.PlaceboDiffBps = placeboDiffBps
	rec.ConditionalEdgeBps = condEdgeBps

	reqE := 200000 * trials

	reason := ""
	switch {
	case digest == "":
		reason = "missing_digest"
	case !dateShiftOK:
		reason = "failed_date_shift_self_check"
	case !paramInvertOK:
		reason = "failed_param_inversion_sanity_check"
	case placeboDiffBps <= 0:
		reason = "no_edge_over_placebo_baseline"
	case condEdgeBps <= 0:
		reason = "negative_fill_conditioned_edge"
	case eValueBps < reqE:
		reason = "insufficient_deflated_e_value"
	}

	if reason != "" {
		rec.Status = StatusTombstoned
		rec.TombstoneReason = reason
		return "TOMBSTONED:" + reason
	}

	rec.Status = StatusVerified
	return "VERIFIED"
}

// PromoteToLive promotes only VERIFIED strategies to LIVE (owner only).
func PromoteToLive(cur realm, id string) {
	assertOwner(cur)
	rec, ok := strategies[id]
	if !ok {
		panic("strategy not found")
	}
	if rec.Status != StatusVerified {
		panic("only VERIFIED strategies can be promoted to LIVE")
	}
	rec.Status = StatusLive
}

// RecordExecution enforces per-trade cap, venue allowlist, and daily circuit breaker.
func RecordExecution(cur realm, id, venue string, notional, deltaPnL int64) string {
	assertOwnerOrAgent(cur)
	rec, ok := strategies[id]
	if !ok {
		panic("strategy not found")
	}
	if rec.Status != StatusLive {
		panic("strategy is not LIVE")
	}
	if venue != rec.AllowedVenue {
		panic("venue rejected by allowlist")
	}
	if notional <= 0 || notional > rec.MaxNotional {
		panic("notional exceeds per-trade cap")
	}
	rec.DailyPnL += deltaPnL
	if rec.MaxDailyLoss > 0 && -rec.DailyPnL >= rec.MaxDailyLoss {
		rec.Status = StatusHalted
		return "HALTED:circuit_breaker_triggered"
	}
	return "OK"
}

// ResetDailyLimits resets daily PnL and optionally resumes a HALTED strategy (owner only).
func ResetDailyLimits(cur realm, id string, resume bool) {
	assertOwner(cur)
	rec, ok := strategies[id]
	if !ok {
		panic("strategy not found")
	}
	rec.DailyPnL = 0
	if resume && rec.Status == StatusHalted {
		rec.Status = StatusLive
	}
}

// Render renders a human-readable on-chain audit dashboard for gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# BotGuard — On-Chain Strategy Gate & Tombstone Ledger\n\n")
	b.WriteString("Pre-registered comparator commitments, deflated e-process verification gates, least-privilege policy caps, and immutable Tombstone records.\n\n")
	b.WriteString("| ID | Name | Status | Venue | Trials | E-Value (bps) | Cond Edge (bps) | Daily PnL | Note |\n")
	b.WriteString("|---|---|---|---|---:|---:|---:|---:|---|\n")

	for _, id := range strategyIDs {
		r := strategies[id]
		note := r.TombstoneReason
		if note == "" {
			note = r.DigestSHA256
			if len(note) > 10 {
				note = note[:10] + "..."
			}
		}
		b.WriteString("| " + r.ID + " | " + r.Name + " | **" + string(r.Status) + "** | " + r.AllowedVenue +
			" | " + strconv.Itoa(r.TrialsCount) + " | " + strconv.Itoa(r.EValueBps) +
			" | " + strconv.Itoa(r.ConditionalEdgeBps) + " | " + strconv.FormatInt(r.DailyPnL, 10) +
			" | " + note + " |\n")
	}
	return b.String()
}
