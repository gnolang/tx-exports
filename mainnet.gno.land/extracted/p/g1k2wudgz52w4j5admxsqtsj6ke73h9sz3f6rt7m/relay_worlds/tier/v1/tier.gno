// Package tier is the difficulty table shared by every world.
// Attempts and budget use 0 for "no limit". Hint penalties are cumulative:
// taking level n costs the sum of the first n entries.
package tier

import "strconv"

const (
	Gentle   = "gentle"
	Standard = "standard"
	Hard     = "hard"
)

type spec struct {
	id           string
	floors       int
	letters      []int
	switches     []int
	attempts     int
	hintLevels   int
	budget       int
	splitDefault bool
	splitLocked  bool
	missPenalty  int
	hintCosts    []int
}

func table() []spec {
	return []spec{
		{Gentle, 3, []int{4, 4, 5}, []int{4, 4, 4}, 0, 3, 0, true, false, 10, []int{15, 30, 60}},
		{Standard, 5, []int{4, 4, 5, 5, 6}, []int{4, 4, 4, 5, 5}, 5, 2, 120, true, true, 10, []int{15, 30}},
		{Hard, 7, []int{5, 5, 6, 6, 7, 7, 8}, []int{5, 5, 5, 6, 6, 6, 6}, 3, 1, 80, true, true, 10, []int{15}},
	}
}

func find(id string) spec {
	for _, row := range table() {
		if row.id == id {
			return row
		}
	}
	panic("Unknown tier.")
}

// Known reports whether id is one of the three tiers.
func Known(id string) bool {
	for _, row := range table() {
		if row.id == id {
			return true
		}
	}
	return false
}

// Floors is how many floors a run of this tier has.
func Floors(id string) int { return find(id).floors }

// Letters is the code length on a 1-based floor.
func Letters(id string, floor int) int {
	row := find(id)
	return at(row.letters, floor)
}

// Switches is the switch count on a 1-based floor.
func Switches(id string, floor int) int {
	row := find(id)
	return at(row.switches, floor)
}

func at(values []int, floor int) int {
	if floor < 1 || floor > len(values) {
		panic("That floor is outside this tier.")
	}
	return values[floor-1]
}

// Attempts is the miss limit per room. Zero means unlimited.
func Attempts(id string) int { return find(id).attempts }

// HintLevels is how many hint levels a room may record.
func HintLevels(id string) int { return find(id).hintLevels }

// Budget is the floor's block budget. Zero means the floor has none.
func Budget(id string) int { return find(id).budget }

// SplitDefault is whether a new run starts with split clues.
func SplitDefault(id string) bool { return find(id).splitDefault }

// SplitLocked is whether the pair can turn the split off.
func SplitLocked(id string) bool { return find(id).splitLocked }

// MissPenalty is the score blocks added for one miss.
func MissPenalty(id string) int { return find(id).missPenalty }

// HintSum is the score blocks for having used `level` hint levels.
func HintSum(id string, level int) int {
	if level < 0 {
		panic("Hint level must not be negative.")
	}
	costs := find(id).hintCosts
	sum := 0
	for i := 0; i < level && i < len(costs); i++ {
		sum += costs[i]
	}
	return sum
}

// Tiers returns the table as one JSON array, in gentle, standard, hard order.
func Tiers() string {
	rows := table()
	out := "["
	for i, row := range rows {
		if i > 0 {
			out += ","
		}
		out += object(row)
	}
	return out + "]"
}

func object(row spec) string {
	return `{"id":"` + row.id +
		`","floors":` + strconv.Itoa(row.floors) +
		`,"letters":` + ints(row.letters) +
		`,"switches":` + ints(row.switches) +
		`,"attempts":` + strconv.Itoa(row.attempts) +
		`,"hintLevels":` + strconv.Itoa(row.hintLevels) +
		`,"budget":` + strconv.Itoa(row.budget) +
		`,"splitDefault":` + bools(row.splitDefault) +
		`,"splitLocked":` + bools(row.splitLocked) +
		`,"missPenalty":` + strconv.Itoa(row.missPenalty) +
		`,"hintPenalties":` + ints(row.hintCosts) + "}"
}

func ints(values []int) string {
	out := "["
	for i, n := range values {
		if i > 0 {
			out += ","
		}
		out += strconv.Itoa(n)
	}
	return out + "]"
}

func bools(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
