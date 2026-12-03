package feed

import (
	"gno.land/p/nt/avl/v0"
)

const (
	maxObservations  = 8
	maxSymbolLength  = 16
	maxMatchIDLength = 64
	maxOutcomeLength = 32
	maxDecimals      = 18
)

// Observation is one scaled price report from a single submitter.
type Observation struct {
	Submitter address
	Value     int64
	Decimals  uint8
	Height    int64
}

// PriceData holds the last observation of each distinct submitter for one
// symbol. Entries are only replaced or appended, and eviction only makes room
// once the window is full, so once three submitters reported a symbol the
// median always keeps at least three sources.
type PriceData struct {
	Observations []Observation
}

// MatchResult is the final outcome of one match, stored exactly once.
type MatchResult struct {
	Outcome   string
	Submitter address
	Height    int64
}

var (
	admin      address
	submitters avl.Tree
	prices     avl.Tree
	results    avl.Tree
)
