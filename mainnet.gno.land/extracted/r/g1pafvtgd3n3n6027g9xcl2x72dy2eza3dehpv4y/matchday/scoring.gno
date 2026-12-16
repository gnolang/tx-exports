package matchday

// points awarded for a pick once a match is final.
const (
	pointsExact   = 3 // exact scoreline
	pointsCorrect = 1 // right result (home win, draw or away win)
	maxGoals      = 20
)

// outcome is the result of a scoreline: 1 home win, 0 draw, -1 away win.
func outcome(home, away int) int {
	switch {
	case home > away:
		return 1
	case home < away:
		return -1
	}
	return 0
}

// scorePick returns the points a predicted scoreline earns against a final one.
func scorePick(pickHome, pickAway, finalHome, finalAway int) int {
	if pickHome == finalHome && pickAway == finalAway {
		return pointsExact
	}
	if outcome(pickHome, pickAway) == outcome(finalHome, finalAway) {
		return pointsCorrect
	}
	return 0
}

func validGoals(n int) bool {
	return n >= 0 && n <= maxGoals
}
