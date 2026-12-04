package raceengine

// Splits returns the milliseconds needed to drill each of four sectors.
// Plans are encoded as three base-four choices and a fixed final sprint.
func Splits(plan int) [4]int {
	if plan < 0 || plan >= 64 {
		panic("plan must be between 0 and 63")
	}
	var sectors [4]int
	for i := 0; i < 3; i++ {
		sectors[i] = 9000 + 1500*(plan%4)
		plan /= 4
	}
	sectors[3] = 4000
	return sectors
}

func FinishMillis(plan int) int {
	total := 0
	for _, millis := range Splits(plan) {
		total += millis
	}
	return total
}

func Winner(red, blue int) string {
	r, b := FinishMillis(red), FinishMillis(blue)
	if r < b {
		return "Red"
	}
	if b < r {
		return "Blue"
	}
	return "tie"
}
