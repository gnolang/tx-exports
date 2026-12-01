package orchard

import (
	"strconv"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
)

// GeneratorVersion is mixed into Version. Raise it when the hillside picker or a rule changes.
const GeneratorVersion = 2

// Trees, and 0 for an empty mound.
const (
	Empty  = 0
	Apple  = 1
	Cherry = 2
	Pine   = 3
	Hive   = 4
)

// Weather at the end of a season.
const (
	Fair    = 0
	Frost   = 1
	Flood   = 2
	Drought = 3
)

const (
	// Seasons is how many seasons one hillside lasts. Each player plants once a season.
	Seasons = 8
	// Plantings is every planting of a run.
	Plantings = Seasons * 2
	// Hand is how many seed packets each player holds.
	Hand = 3
	tries = 16
	// zoneTries is how many places one season's weather may try before the hillside is redrawn.
	zoneTries = 16
)

type bounds struct {
	cols    int
	rows    int
	holes   int
	weather []int // seasons 2 to 8, before the shuffle. Season 1 is always fair.
	budget  int
}

func boundsOf(id string) bounds {
	switch id {
	case tier.Gentle:
		return bounds{5, 4, 2, []int{Frost, Flood, Fair, Fair, Fair, Fair, Fair}, 0}
	case tier.Standard:
		return bounds{6, 4, 4, []int{Frost, Frost, Flood, Flood, Drought, Fair, Fair}, 240}
	case tier.Hard:
		return bounds{6, 4, 4, []int{Frost, Frost, Frost, Flood, Flood, Drought, Drought}, 160}
	default:
		panic("Unknown tier.")
	}
}

// Budget is the block budget of the whole hillside, from acceptance. Zero is no limit.
func Budget(tierID string) int { return boundsOf(tierID).budget }

// deck is the seed bag before the shuffle: 22 packets for 16 plantings and two full hands.
func deck() []int {
	out := []int{}
	for _, row := range [][2]int{{Apple, 6}, {Cherry, 6}, {Pine, 5}, {Hive, 5}} {
		for i := 0; i < row[1]; i++ {
			out = append(out, row[0])
		}
	}
	return out
}

// TreeName is the packet name the reads use.
func TreeName(kind int) string {
	switch kind {
	case Apple:
		return "apple"
	case Cherry:
		return "cherry"
	case Pine:
		return "pine"
	case Hive:
		return "hive"
	default:
		return ""
	}
}

// WeatherName is the almanac name the reads use.
func WeatherName(kind int) string {
	switch kind {
	case Frost:
		return "frost"
	case Flood:
		return "flood"
	case Drought:
		return "drought"
	default:
		return "fair"
	}
}

// Tiers is the shared difficulty table with this kind's hillside, weather and budget.
// Every Orchard run is one floor and open: nothing is hidden, so there is no split.
func Tiers() string {
	ids := []string{tier.Gentle, tier.Standard, tier.Hard}
	out := "["
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		out += tierObject(id)
	}
	return out + "]"
}

func tierObject(id string) string {
	b := boundsOf(id)
	frost, flood, drought := 0, 0, 0
	for _, w := range b.weather {
		switch w {
		case Frost:
			frost++
		case Flood:
			flood++
		case Drought:
			drought++
		}
	}
	return `{"id":"` + id +
		`","floors":1,"attempts":0,"hintLevels":0` +
		`,"budget":` + strconv.Itoa(b.budget) +
		`,"splitDefault":false,"splitLocked":false` +
		`,"missPenalty":` + strconv.Itoa(tier.MissPenalty(id)) +
		`,"hintPenalties":[]` +
		`,"grid":[` + strconv.Itoa(b.cols) + "," + strconv.Itoa(b.rows) + `]` +
		`,"mounds":` + strconv.Itoa(b.cols*b.rows-b.holes) +
		`,"seasons":` + strconv.Itoa(Seasons) +
		`,"weather":{"frost":` + strconv.Itoa(frost) + `,"flood":` + strconv.Itoa(flood) + `,"drought":` + strconv.Itoa(drought) + `}}`
}
