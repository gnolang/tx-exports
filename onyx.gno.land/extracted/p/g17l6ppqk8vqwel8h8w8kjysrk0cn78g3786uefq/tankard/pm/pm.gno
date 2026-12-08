// Package pm implements the parimutuel market math and market types for
// Tankard, the Gno.land tavern's prediction market.
//
// In a parimutuel market every stake goes into one pot per market. When the
// market resolves, the losing side's pot (minus the house fee) is split
// between the winning stakers in proportion to their stake. Winners always
// get their own stake back plus their share of the losers' pot.
//
// All money math is integer-only (ugnot) with explicit floor rounding, so the
// realm never touches floats and every payout is deterministic.
package pm

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

// FeeBps is the house fee in basis points (200 = 2%), taken from the losing
// pool only. Winners never pay a fee on their own returned stake.
const FeeBps int64 = 200

// Bps is one hundred percent in basis points.
const Bps int64 = 10000

// Status is the lifecycle state of a market.
type Status int

const (
	// Open: bets are accepted until CloseTime.
	Open Status = iota
	// Resolved: a winning outcome is set; winners can claim.
	Resolved
	// Void: the market was cancelled; every bettor can reclaim their stake.
	Void
)

func (s Status) String() string {
	switch s {
	case Open:
		return "open"
	case Resolved:
		return "resolved"
	case Void:
		return "void"
	}
	return "unknown"
}

// Outcome is one possible result of a market, with the total staked on it.
type Outcome struct {
	Name string
	Pool int64
}

// Market is a single parimutuel prediction market.
type Market struct {
	ID              uint64
	Question        string
	Outcomes        []Outcome
	Category        string
	Source          string // where the result will be checked
	CloseTime       time.Time
	CreatedAt       time.Time
	MinBet          int64
	Status          Status
	WinningOutcome  int // -1 until resolved
	ResolutionNote  string
	FeeCollected    int64
	TotalStaked     int64
	DistinctBettors int
}

var (
	ErrEmptyQuestion   = errors.New("pm: question is empty")
	ErrTooFewOutcomes  = errors.New("pm: need at least 2 outcomes")
	ErrTooManyOutcomes = errors.New("pm: at most 6 outcomes")
	ErrEmptyOutcome    = errors.New("pm: outcome name is empty")
	ErrDupOutcome      = errors.New("pm: duplicate outcome name")
	ErrCloseInPast     = errors.New("pm: close time must be in the future")
	ErrMinBetTooLow    = errors.New("pm: minimum bet must be at least 1000 ugnot")
	ErrBadOutcome      = errors.New("pm: outcome index out of range")
	ErrMarketNotOpen   = errors.New("pm: market is not open")
	ErrMarketClosed    = errors.New("pm: market is closed for bets")
	ErrBetTooSmall     = errors.New("pm: bet below minimum")
	ErrNotResolved     = errors.New("pm: market is not resolved")
	ErrNotClosed       = errors.New("pm: market has not reached its close time")
	ErrNoStake         = errors.New("pm: no stake on this outcome")
)

// MinAllowedBet is the smallest stake a market may accept, in ugnot.
const MinAllowedBet int64 = 1000

// MaxQuestionLen bounds the question length so render output stays readable.
const MaxQuestionLen = 140

// NewMarket validates inputs and returns a ready-to-store market.
func NewMarket(id uint64, question string, outcomes []string, category, source string, closeTime, now time.Time, minBet int64) (*Market, error) {
	question = strings.TrimSpace(question)
	if question == "" {
		return nil, ErrEmptyQuestion
	}
	if len(question) > MaxQuestionLen {
		question = question[:MaxQuestionLen]
	}
	if len(outcomes) < 2 {
		return nil, ErrTooFewOutcomes
	}
	if len(outcomes) > 6 {
		return nil, ErrTooManyOutcomes
	}
	seen := map[string]bool{}
	ocs := make([]Outcome, len(outcomes))
	for i, name := range outcomes {
		name = strings.TrimSpace(name)
		if name == "" {
			return nil, ErrEmptyOutcome
		}
		key := strings.ToLower(name)
		if seen[key] {
			return nil, ErrDupOutcome
		}
		seen[key] = true
		ocs[i] = Outcome{Name: name}
	}
	if !closeTime.After(now) {
		return nil, ErrCloseInPast
	}
	if minBet < MinAllowedBet {
		return nil, ErrMinBetTooLow
	}
	return &Market{
		ID:             id,
		Question:       question,
		Outcomes:       ocs,
		Category:       strings.TrimSpace(category),
		Source:         strings.TrimSpace(source),
		CloseTime:      closeTime.UTC(),
		CreatedAt:      now.UTC(),
		MinBet:         minBet,
		Status:         Open,
		WinningOutcome: -1,
	}, nil
}

// TotalPool returns the total staked across all outcomes.
func (m *Market) TotalPool() int64 {
	var total int64
	for _, o := range m.Outcomes {
		total += o.Pool
	}
	return total
}

// IsAcceptingBets reports whether a bet can be placed at time now.
func (m *Market) IsAcceptingBets(now time.Time) bool {
	return m.Status == Open && now.Before(m.CloseTime)
}

// ValidateBet checks a new bet against the market state.
func (m *Market) ValidateBet(outcome int, amount int64, now time.Time) error {
	if m.Status != Open {
		return ErrMarketNotOpen
	}
	if !now.Before(m.CloseTime) {
		return ErrMarketClosed
	}
	if outcome < 0 || outcome >= len(m.Outcomes) {
		return ErrBadOutcome
	}
	if amount < m.MinBet {
		return ErrBetTooSmall
	}
	return nil
}

// Stake records amount on outcome. The caller has already validated the bet.
func (m *Market) Stake(outcome int, amount int64) {
	m.Outcomes[outcome].Pool += amount
	m.TotalStaked += amount
}

// ValidateResolve checks the market can resolve on winningOutcome at now.
func (m *Market) ValidateResolve(winningOutcome int, now time.Time) error {
	if m.Status != Open {
		return ErrMarketNotOpen
	}
	if now.Before(m.CloseTime) {
		return ErrNotClosed
	}
	if winningOutcome < 0 || winningOutcome >= len(m.Outcomes) {
		return ErrBadOutcome
	}
	return nil
}

// Resolve sets the winning outcome and computes the house fee, taken from the
// losing pool. It returns the fee collected.
func (m *Market) Resolve(winningOutcome int, note string) int64 {
	m.Status = Resolved
	m.WinningOutcome = winningOutcome
	m.ResolutionNote = strings.TrimSpace(note)
	fee, _ := m.FeeAndDistributable()
	m.FeeCollected = fee
	return fee
}

// FeeAndDistributable splits the losing pool into the house fee and the
// amount shared by winners. For a resolved market the losing pool is every
// coin not staked on the winning outcome.
func (m *Market) FeeAndDistributable() (fee, distributable int64) {
	if m.WinningOutcome < 0 {
		return 0, 0
	}
	losing := m.TotalPool() - m.Outcomes[m.WinningOutcome].Pool
	fee = losing * FeeBps / Bps
	return fee, losing - fee
}

// Payout returns what a stake of stake on the winning outcome can claim:
// the stake back plus a pro-rata share of the distributable losing pool.
// Returns 0 for a stake on any losing outcome. Rounds down; the rounding dust
// (at most a few ugnot per claim) stays locked in the realm.
func (m *Market) Payout(stake int64) int64 {
	if m.Status != Resolved || m.WinningOutcome < 0 || stake <= 0 {
		return 0
	}
	winPool := m.Outcomes[m.WinningOutcome].Pool
	if winPool <= 0 {
		return 0
	}
	_, distributable := m.FeeAndDistributable()
	return stake + distributable*stake/winPool
}

// ImpliedProbBps returns the market-implied probability of outcome i in
// basis points (pool share). Returns 0 for an empty market.
func (m *Market) ImpliedProbBps(i int) int64 {
	total := m.TotalPool()
	if total <= 0 || i < 0 || i >= len(m.Outcomes) {
		return 0
	}
	return m.Outcomes[i].Pool * Bps / total
}

// OddsText renders the implied probability of outcome i like "62%".
func (m *Market) OddsText(i int) string {
	bps := m.ImpliedProbBps(i)
	whole := bps / 100
	return strconv.FormatInt(whole, 10) + "%"
}

// MultiplierText renders the gross return per 1 GNOT staked on outcome i if
// it won right now, like "x1.85". It assumes the current pools are final.
func (m *Market) MultiplierText(i int) string {
	pool := int64(0)
	if i >= 0 && i < len(m.Outcomes) {
		pool = m.Outcomes[i].Pool
	}
	if pool <= 0 {
		return "-"
	}
	losing := m.TotalPool() - pool
	distributable := losing - losing*FeeBps/Bps
	// gross multiplier in thousandths: (pool + distributable) / pool
	milli := (pool + distributable) * 1000 / pool
	return "x" + formatMilli(milli)
}

func formatMilli(milli int64) string {
	whole := milli / 1000
	frac := milli % 1000
	fs := strconv.FormatInt(frac+1000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	if fs == "" {
		return strconv.FormatInt(whole, 10)
	}
	return strconv.FormatInt(whole, 10) + "." + fs
}
