package race

import (
	"crypto/sha256"
	"strconv"
)

const ticks = 30

var conditions = [6]int{0, 1, 2, 1, 0, 2}
var pace = [3][3]int{{122, 83, 93}, {94, 113, 101}, {100, 94, 113}}

func finish(seed string) [3]int {
	digest := sha256.Sum256([]byte(seed))
	state := int64(digest[0])*16777216 + int64(digest[1])*65536 + int64(digest[2])*256 + int64(digest[3])
	var scores [3]int
	for tick := 0; tick < ticks; tick++ {
		for lane := 0; lane < 3; lane++ {
			state = (1664525*state + 1013904223) % 4294967296
			scores[lane] += pace[lane][conditions[tick/5]] + int(state>>16)%81 - 40
		}
	}
	return scores
}

func leader(scores [3]int) int {
	best := 0
	for lane := 1; lane < len(scores); lane++ {
		if scores[lane] > scores[best] {
			best = lane
		}
	}
	return best
}

func forecast() [3]int {
	var wins [3]int
	for sample := 0; sample < 48; sample++ {
		wins[leader(finish("pitwall-scout-v1:"+strconv.Itoa(sample)))]++
	}
	return wins
}
