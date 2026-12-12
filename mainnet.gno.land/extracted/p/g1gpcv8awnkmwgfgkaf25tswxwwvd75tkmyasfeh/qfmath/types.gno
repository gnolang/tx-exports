package qfmath

import "errors"

const (
	// Scale is the fixed-point multiplier (1e6) used across weights and coefficients.
	Scale uint64 = 1_000_000

	// BpsDenominator is 100% expressed in basis points.
	BpsDenominator uint64 = 10_000

	// ModeStandardQF computes classic quadratic funding: sum_{i!=j} sqrt(c_i)*sqrt(c_j).
	ModeStandardQF uint8 = 0

	// ModePairwiseQF applies pairwise coordination penalties across shared projects.
	ModePairwiseQF uint8 = 1
)

var (
	ErrInvalidConfig    = errors.New("qfmath: invalid allocation configuration")
	ErrDivisionByZero   = errors.New("qfmath: division by zero")
	ErrOverflow         = errors.New("qfmath: uint64 arithmetic overflow")
	ErrNegativeAmount   = errors.New("qfmath: negative contribution amount")
)

// Config defines round-level parameters for deterministic integer allocation.
type Config struct {
	Mode             uint8
	MatchingPool     int64
	StartBlock       int64
	EndBlock         int64
	ConvictionMaxBPS int64
	PairwiseM        int64
	MaxCapBPS        int64
}

// ContributionInput represents a single raw contribution event or pre-aggregated record.
type ContributionInput struct {
	Contributor string
	ProjectID   uint64
	Amount      int64
	BlockHeight int64
}

// ProjectResult contains the deterministic scoring and payout output for a project.
type ProjectResult struct {
	ProjectID          uint64
	DirectTotal        int64
	EffectiveTotal     int64
	UniqueContributors int
	Score              uint64
	MatchedAmount      int64
}
