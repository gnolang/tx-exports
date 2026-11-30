package liberties

import "math"

// StartingRating is assigned to a player on their first game.
const StartingRating = 1000

// kFactor controls how fast ratings move. 32 is the common default for
// players below master strength, which fits a hackathon demo well.
const kFactor = 32.0

// UpdateElo returns the new ratings for Black and White after a game,
// given their ratings going in. score is from Black's perspective:
// 1.0 for a Black win, 0.0 for a White win, 0.5 for a draw.
func UpdateElo(blackRating, whiteRating int, blackScore float64) (newBlack, newWhite int) {
	expectedBlack := 1.0 / (1.0 + math.Pow(10, float64(whiteRating-blackRating)/400.0))
	expectedWhite := 1.0 - expectedBlack
	whiteScore := 1.0 - blackScore

	deltaBlack := kFactor * (blackScore - expectedBlack)
	deltaWhite := kFactor * (whiteScore - expectedWhite)

	newBlack = blackRating + roundInt(deltaBlack)
	newWhite = whiteRating + roundInt(deltaWhite)
	return newBlack, newWhite
}

// ScoreFor returns the Elo outcome score (1, 0.5, or 0) for Black given a
// finished game's winner field (empty string means a draw).
func ScoreFor(winner, black string) float64 {
	switch {
	case winner == "":
		return 0.5
	case winner == black:
		return 1.0
	default:
		return 0.0
	}
}

func roundInt(f float64) int {
	if f >= 0 {
		return int(math.Floor(f + 0.5))
	}
	return -int(math.Floor(-f + 0.5))
}
