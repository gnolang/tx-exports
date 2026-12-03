package feed

import (
	"math/overflow"
)

// GetPrice reports the median over the stored observations of a symbol. The
// returned decimals and height belong to the median observation; for an even
// count that is the upper of the two middle observations.
func GetPrice(symbol string) (int64, uint8, int64, bool) {
	book, ok := prices.Get(symbol).(PriceData)
	if !ok || len(book.Observations) == 0 {
		return 0, 0, 0, false
	}
	median, decimals, height := medianObservation(book.Observations)
	return median, decimals, height, true
}

func GetResult(matchID string) (string, int64, bool) {
	result, ok := results.Get(matchID).(MatchResult)
	if !ok {
		return "", 0, false
	}
	return result.Outcome, result.Height, true
}

// GetSubmitters returns the registered submitter addresses in key order.
func GetSubmitters() []address {
	list := make([]address, 0, submitters.Size())
	submitters.Iterate("", "", func(_ string, value any) bool {
		if submitter, ok := value.(address); ok {
			list = append(list, submitter)
		}
		return false
	})
	return list
}

// GetLatestHeight reports the newest stored observation height for a symbol,
// or 0 when the symbol has no observations.
func GetLatestHeight(symbol string) int64 {
	book, ok := prices.Get(symbol).(PriceData)
	if !ok {
		return 0
	}
	latest := int64(0)
	for _, observation := range book.Observations {
		if observation.Height > latest {
			latest = observation.Height
		}
	}
	return latest
}

func medianObservation(observations []Observation) (int64, uint8, int64) {
	sorted := make([]Observation, len(observations))
	copy(sorted, observations)
	insertionSortObservations(sorted)

	upper := sorted[len(sorted)/2]
	if len(sorted)%2 == 1 {
		return upper.Value, upper.Decimals, upper.Height
	}
	lower := sorted[len(sorted)/2-1]
	sum, ok := overflow.Add64(lower.Value, upper.Value)
	if !ok {
		panic("median overflow")
	}
	return sum / 2, upper.Decimals, upper.Height
}

func observationLess(a, b Observation) bool {
	if a.Value != b.Value {
		return a.Value < b.Value
	}
	// Equal values must still order deterministically so the reported
	// decimals and height of an even count median are reproducible.
	return a.Submitter < b.Submitter
}

func insertionSortObservations(observations []Observation) {
	for i := 1; i < len(observations); i++ {
		for j := i; j > 0 && observationLess(observations[j], observations[j-1]); j-- {
			observations[j], observations[j-1] = observations[j-1], observations[j]
		}
	}
}
