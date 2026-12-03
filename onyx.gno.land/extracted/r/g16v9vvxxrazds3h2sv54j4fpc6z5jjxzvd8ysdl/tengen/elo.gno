package tengen

import "math"

// computeEloDelta computes deterministic Elo rating adjustments for Black and White.
// outcome: 1.0 = Black win, 0.0 = White win, 0.5 = Draw.
func computeEloDelta(ratingBlack, ratingWhite int, outcome float64) (newBlack, newWhite int) {
	expBlack := 1.0 / (1.0 + math.Pow(10.0, float64(ratingWhite-ratingBlack)/400.0))
	expWhite := 1.0 - expBlack

	deltaBlack := int(math.Floor(float64(KFactor)*(outcome-expBlack) + 0.5))
	deltaWhite := int(math.Floor(float64(KFactor)*((1.0-outcome)-expWhite) + 0.5))

	newBlack = ratingBlack + deltaBlack
	newWhite = ratingWhite + deltaWhite
	if newBlack < MinRating {
		newBlack = MinRating
	}
	if newWhite < MinRating {
		newWhite = MinRating
	}
	return newBlack, newWhite
}
