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

// BoardCommit stores an immutable hash commitment for a live-generated 36-board session.
type BoardCommit struct {
	SessionID    string
	BoardHash    string
	MarketWindow string
}

// ScanBucket aggregates survival statistics by the mine count k at which BotGuard was scanned.
type ScanBucket struct {
	Runs         int
	TotalCleared int
}

var (
	boardCommits     = make(map[string]*BoardCommit)
	boardCommitIDs   = []string{}
	totalRuns        = 0
	totalClears      = 0
	totalClearedSum  = 0
	scanBuckets      = make(map[int]*ScanBucket)
	trapKills        = make(map[string]int)
	exitLedgers      = make(map[string]*ExitFragilityRecord)
	exitLedgerAssets = []string{}
)

// TriageClass classifies a market shock into peacetime standby,
// Type A (headline overreaction / pseudo-failure), or Type B (structural fatal failure).
type TriageClass string

const (
	TriageStandby     TriageClass = "STANDBY"
	TriageTypeAPseudo TriageClass = "TYPE_A_HEADLINE_PSEUDO"
	TriageTypeBFatal  TriageClass = "TYPE_B_STRUCTURAL_FATAL"
)

// ExitFragilityRecord tracks peacetime exit liquidity & hidden correlation (>0.70 = 7000 bps)
// and deterministic Type A vs. Type B triage when Forced Flow hits.
type ExitFragilityRecord struct {
	Asset                 string
	RedemptionHeadroomBps int
	OrderbookDepthUsd     int64
	HiddenCorrBps         int
	StructuralHealthOK    bool
	FragilityFlag         bool
	LastTriage            TriageClass
	LastForcedSupplyUsd   int64
	LastHeadlineShockBps  int
	LastReason            string
}

// RecordExitFragility logs peacetime fragility (rETH redemption headroom, orderbook depth,
// and hidden correlation > 0.70) to the on-chain ledger before any crash occurs.
func RecordExitFragility(
	cur realm,
	asset string,
	redemptionHeadroomBps int,
	orderbookDepthUsd int64,
	hiddenCorrBps int,
	structuralHealthOK bool,
) string {
	assertOwnerOrAgent(cur)
	if asset == "" {
		panic("asset is required")
	}
	if orderbookDepthUsd <= 0 {
		panic("orderbookDepthUsd must be positive")
	}
	if redemptionHeadroomBps < 0 || hiddenCorrBps < 0 || hiddenCorrBps > 10000 {
		panic("bps parameter out of range")
	}
	fragile := hiddenCorrBps > 7000 || redemptionHeadroomBps < 500 || !structuralHealthOK
	reason := "peacetime_exit_healthy"
	if fragile {
		reason = "peacetime_fragile_watch"
	}
	if _, exists := exitLedgers[asset]; !exists {
		exitLedgerAssets = append(exitLedgerAssets, asset)
	}
	exitLedgers[asset] = &ExitFragilityRecord{
		Asset:                 asset,
		RedemptionHeadroomBps: redemptionHeadroomBps,
		OrderbookDepthUsd:     orderbookDepthUsd,
		HiddenCorrBps:         hiddenCorrBps,
		StructuralHealthOK:    structuralHealthOK,
		FragilityFlag:         fragile,
		LastTriage:            TriageStandby,
		LastReason:            reason,
	}
	if fragile {
		return "FRAGILE_WATCH"
	}
	return "STANDBY_OK"
}

// EvaluateForcedFlow runs deterministic Type A vs. Type B binary triage
// (exit narrowness x forced supply x structural health) when Forced Flow overlaps.
// If Type B fires and linkedStrategyID is LIVE, the strategy is automatically HALTED.
func EvaluateForcedFlow(
	cur realm,
	asset, linkedStrategyID string,
	forcedSupplyUsd int64,
	headlineShockBps int,
	structuralHealthOK bool,
) string {
	assertOwnerOrAgent(cur)
	rec, ok := exitLedgers[asset]
	if !ok {
		panic("asset not registered in exit ledger")
	}
	rec.StructuralHealthOK = structuralHealthOK
	rec.LastForcedSupplyUsd = forcedSupplyUsd
	rec.LastHeadlineShockBps = headlineShockBps
	rec.FragilityFlag = rec.HiddenCorrBps > 7000 || rec.RedemptionHeadroomBps < 500 || !structuralHealthOK

	if forcedSupplyUsd <= 0 && headlineShockBps <= 0 {
		rec.LastTriage = TriageStandby
		rec.LastReason = "no_forced_flow"
		return string(TriageStandby)
	}

	fatalReason := ""
	switch {
	case !structuralHealthOK:
		fatalReason = "structural_health_compromised"
	case forcedSupplyUsd >= rec.OrderbookDepthUsd:
		fatalReason = "forced_supply_exceeds_orderbook_depth"
	case rec.HiddenCorrBps > 7000 && forcedSupplyUsd*2 >= rec.OrderbookDepthUsd:
		fatalReason = "hidden_corr_gt_070_exit_crunch"
	case rec.RedemptionHeadroomBps < 500 && forcedSupplyUsd*4 >= rec.OrderbookDepthUsd:
		fatalReason = "redemption_headroom_exhausted"
	}

	if fatalReason != "" {
		rec.LastTriage = TriageTypeBFatal
		rec.LastReason = fatalReason
		if linkedStrategyID != "" {
			if strat, exists := strategies[linkedStrategyID]; exists && strat.Status == StatusLive {
				strat.Status = StatusHalted
				strat.TombstoneReason = "exit_audit_type_b:" + fatalReason
			}
		}
		return string(TriageTypeBFatal) + ":" + fatalReason
	}

	rec.LastTriage = TriageTypeAPseudo
	rec.LastReason = "headline_overreaction_exit_intact"
	return string(TriageTypeAPseudo) + ":headline_overreaction_exit_intact"
}

// CommitBoardSession records a deterministic SHA-256 hash of a real-market board session on-chain.
func CommitBoardSession(cur realm, sessionID, boardHash, marketWindow string) {
	assertOwnerOrAgent(cur)
	if sessionID == "" || boardHash == "" {
		panic("sessionID and boardHash are required")
	}
	if _, exists := boardCommits[sessionID]; !exists {
		boardCommitIDs = append(boardCommitIDs, sessionID)
	}
	boardCommits[sessionID] = &BoardCommit{
		SessionID:    sessionID,
		BoardHash:    boardHash,
		MarketWindow: marketWindow,
	}
}

// SubmitRun records a player's minesweeper run outcome, scan timing (k), and killer strategy on-chain.
func SubmitRun(cur realm, sessionID string, clearedBoards, scanK int, scannedStrategy, killerStrategy string) string {
	if clearedBoards < 0 || clearedBoards > 36 {
		panic("clearedBoards out of range")
	}
	if scanK < 0 || scanK > 8 {
		panic("scanK out of range")
	}
	totalRuns++
	totalClearedSum += clearedBoards
	if clearedBoards == 36 {
		totalClears++
	}
	b, ok := scanBuckets[scanK]
	if !ok {
		b = &ScanBucket{}
		scanBuckets[scanK] = b
	}
	b.Runs++
	b.TotalCleared += clearedBoards
	if killerStrategy != "" {
		trapKills[killerStrategy]++
	}
	return "RECORDED"
}

// Render renders a human-readable on-chain audit dashboard for gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# BotGuard — On-Chain Strategy Gate & Tombstone Ledger\n\n")
	b.WriteString("Pre-registered comparator commitments, deflated e-process verification gates, least-privilege policy caps, immutable Tombstone records, and live 3x3 Real-Market Minesweeper telemetry.\n\n")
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

	if len(exitLedgerAssets) > 0 {
		b.WriteString("\n## Exit Fragility & Forced-Flow Triage (Plan A)\n\n")
		b.WriteString("| Asset | Redemption Headroom (bps) | Orderbook Depth (USD) | Hidden Corr (bps) | Fragile | Triage | Forced Supply (USD) | Reason |\n")
		b.WriteString("|---|---:|---:|---:|---|---|---:|---|\n")
		for _, asset := range exitLedgerAssets {
			e := exitLedgers[asset]
			flag := "NO"
			if e.FragilityFlag {
				flag = "YES"
			}
			b.WriteString("| " + e.Asset +
				" | " + strconv.Itoa(e.RedemptionHeadroomBps) +
				" | " + strconv.FormatInt(e.OrderbookDepthUsd, 10) +
				" | " + strconv.Itoa(e.HiddenCorrBps) +
				" | " + flag +
				" | **" + string(e.LastTriage) + "**" +
				" | " + strconv.FormatInt(e.LastForcedSupplyUsd, 10) +
				" | " + e.LastReason + " |\n")
		}
	}

	if len(boardCommitIDs) > 0 {
		b.WriteString("\n## Live Board Commitments\n\n")
		b.WriteString("| Session | Market Window | Board SHA-256 |\n")
		b.WriteString("|---|---|---|\n")
		for _, sid := range boardCommitIDs {
			c := boardCommits[sid]
			h := c.BoardHash
			if len(h) > 16 {
				h = h[:16] + "..."
			}
			b.WriteString("| " + c.SessionID + " | " + c.MarketWindow + " | `" + h + "` |\n")
		}
	}

	if totalRuns > 0 {
		avg := totalClearedSum / totalRuns
		b.WriteString("\n## Minesweeper Telemetry (Scan Timing & Tombstone Traps)\n\n")
		b.WriteString("- Total Runs: **" + strconv.Itoa(totalRuns) + "** | Full Clears (36/36): **" + strconv.Itoa(totalClears) + "** | Avg Cleared: **" + strconv.Itoa(avg) + "/36**\n\n")
		b.WriteString("| Scan Timing (k mines) | Runs | Avg Cleared |\n")
		b.WriteString("|---|---:|---:|\n")
		for k := 0; k <= 8; k++ {
			if bk, ok := scanBuckets[k]; ok && bk.Runs > 0 {
				label := "k=" + strconv.Itoa(k)
				if k == 0 {
					label = "No Scan"
				}
				b.WriteString("| " + label + " | " + strconv.Itoa(bk.Runs) + " | " + strconv.Itoa(bk.TotalCleared/bk.Runs) + "/36 |\n")
			}
		}
		if len(trapKills) > 0 {
			b.WriteString("\n| Strategy (Tombstone Trap) | Players Eliminated |\n")
			b.WriteString("|---|---:|\n")
			for _, id := range strategyIDs {
				if cnt, ok := trapKills[id]; ok && cnt > 0 {
					b.WriteString("| `" + id + "` | " + strconv.Itoa(cnt) + " |\n")
				}
			}
		}
	}
	return b.String()
}
