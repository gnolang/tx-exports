package seatmatch

import "testing"

func setChoices(in *Input, seat int, choices ...uint8) {
	in.Counts[seat] = uint8(len(choices))
	for i, c := range choices {
		in.Choices[seat][i] = c
	}
}

func assertPermutation(t *testing.T, n int, res Result) {
	t.Helper()
	var seen [MaxSeats + 1]bool
	for i := 0; i < n; i++ {
		f := res.Final[i]
		if f < 1 || int(f) > n {
			t.Fatalf("seat %d final %d out of range", i+1, f)
		}
		if seen[f] {
			t.Fatalf("seat %d assigned twice", f)
		}
		seen[f] = true
		if res.Round[i] < 1 || res.Round[i] > MaxRounds {
			t.Fatalf("seat %d round %d out of range", i+1, res.Round[i])
		}
	}
	for s := 1; s <= n; s++ {
		if !seen[s] {
			t.Fatalf("seat %d unassigned", s)
		}
	}
}

func TestAbstentionKeepsEverySeat(t *testing.T) {
	var in Input
	in.SeatCount = 2
	res := Match(in)
	assertPermutation(t, 2, res)
	if res.Final != [MaxSeats]uint8{1, 2} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.Round != [MaxSeats]uint8{1, 1} {
		t.Fatalf("round = %v", res.Round)
	}
	if res.RoundCount != 1 || res.Rounds[0].CycleCount != 2 {
		t.Fatalf("rounds = %d cycles = %d", res.RoundCount, res.Rounds[0].CycleCount)
	}
}

func TestTwoWayTrade(t *testing.T) {
	var in Input
	in.SeatCount = 2
	setChoices(&in, 0, 2)
	setChoices(&in, 1, 1)
	res := Match(in)
	assertPermutation(t, 2, res)
	if res.Final != [MaxSeats]uint8{2, 1} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.Round != [MaxSeats]uint8{1, 1} {
		t.Fatalf("round = %v", res.Round)
	}
	if res.Rounds[0].Cycles[0].Count != 2 {
		t.Fatalf("cycle count = %d", res.Rounds[0].Cycles[0].Count)
	}
	if res.Rounds[0].Cycles[0].Seats[0] != 1 || res.Rounds[0].Cycles[0].Seats[1] != 2 {
		t.Fatalf("cycle seats = %v", res.Rounds[0].Cycles[0].Seats)
	}
}

func TestPrintFairThreeWayTrade(t *testing.T) {
	var in Input
	in.SeatCount = 4
	setChoices(&in, 0, 2, 3)
	setChoices(&in, 1, 3)
	setChoices(&in, 2, 1)
	// Seat 4 abstains and keeps Photography.
	res := Match(in)
	assertPermutation(t, 4, res)
	if res.Final != [MaxSeats]uint8{2, 3, 1, 4} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.Round != [MaxSeats]uint8{1, 1, 1, 1} {
		t.Fatalf("round = %v", res.Round)
	}
	if res.RoundCount != 1 || res.Rounds[0].CycleCount != 2 {
		t.Fatalf("rounds = %d cycles = %d", res.RoundCount, res.Rounds[0].CycleCount)
	}
	first := res.Rounds[0].Cycles[0]
	if first.Count != 3 || first.Seats[0] != 1 || first.Seats[1] != 2 || first.Seats[2] != 3 {
		t.Fatalf("first cycle = %v", first)
	}
	second := res.Rounds[0].Cycles[1]
	if second.Count != 1 || second.Seats[0] != 4 {
		t.Fatalf("second cycle = %v", second)
	}
}

func TestDisjointCycles(t *testing.T) {
	var in Input
	in.SeatCount = 4
	setChoices(&in, 0, 2)
	setChoices(&in, 1, 1)
	setChoices(&in, 2, 4)
	setChoices(&in, 3, 3)
	res := Match(in)
	assertPermutation(t, 4, res)
	if res.Final != [MaxSeats]uint8{2, 1, 4, 3} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.RoundCount != 1 || res.Rounds[0].CycleCount != 2 {
		t.Fatalf("rounds = %d cycles = %d", res.RoundCount, res.Rounds[0].CycleCount)
	}
	if res.Rounds[0].Cycles[0].Seats[0] != 1 || res.Rounds[0].Cycles[1].Seats[0] != 3 {
		t.Fatalf("cycle order = %v, %v", res.Rounds[0].Cycles[0], res.Rounds[0].Cycles[1])
	}
}

func TestCompetitionForOneSeat(t *testing.T) {
	var in Input
	in.SeatCount = 3
	setChoices(&in, 0, 2)
	setChoices(&in, 1, 1)
	setChoices(&in, 2, 1)
	res := Match(in)
	assertPermutation(t, 3, res)
	if res.Final != [MaxSeats]uint8{2, 1, 3} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.Round != [MaxSeats]uint8{1, 1, 2} {
		t.Fatalf("round = %v", res.Round)
	}
	if res.RoundCount != 2 {
		t.Fatalf("round count = %d", res.RoundCount)
	}
	if res.Rounds[0].Cycles[0].Seats[0] != 1 || res.Rounds[1].Cycles[0].Seats[0] != 3 {
		t.Fatalf("cycles = %v %v", res.Rounds[0].Cycles[0], res.Rounds[1].Cycles[0])
	}
}

func TestFallbackChainNeedsFourRounds(t *testing.T) {
	var in Input
	in.SeatCount = 4
	setChoices(&in, 1, 1)
	setChoices(&in, 2, 2)
	setChoices(&in, 3, 3)
	res := Match(in)
	assertPermutation(t, 4, res)
	if res.Final != [MaxSeats]uint8{1, 2, 3, 4} {
		t.Fatalf("final = %v", res.Final)
	}
	if res.Round != [MaxSeats]uint8{1, 2, 3, 4} {
		t.Fatalf("round = %v", res.Round)
	}
	if res.RoundCount != 4 {
		t.Fatalf("round count = %d", res.RoundCount)
	}
	for r := 0; r < 4; r++ {
		if res.Rounds[r].CycleCount != 1 || res.Rounds[r].Cycles[0].Count != 1 {
			t.Fatalf("round %d cycles = %v", r+1, res.Rounds[r])
		}
	}
}

// A listed choice after the first remaining candidate is still part of the
// documented input domain and must be checked up front.
func TestMatchRejectsEveryListedChoiceID(t *testing.T) {
	var in Input
	in.SeatCount = 4
	setChoices(&in, 0, 2, 9)
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
			}
		}()
		Match(in)
	}()
	if !panicked {
		t.Fatal("Match accepted a later out-of-range choice ID")
	}
}

func TestTwelveSeatCycle(t *testing.T) {
	var in Input
	in.SeatCount = 12
	for i := 0; i < 12; i++ {
		setChoices(&in, i, uint8((i+1)%12+1))
	}
	res := Match(in)
	assertPermutation(t, 12, res)
	if res.RoundCount != 1 || res.Rounds[0].CycleCount != 1 {
		t.Fatalf("rounds = %d cycles = %d", res.RoundCount, res.Rounds[0].CycleCount)
	}
	cyc := res.Rounds[0].Cycles[0]
	if cyc.Count != 12 {
		t.Fatalf("cycle count = %d", cyc.Count)
	}
	for i := 0; i < 12; i++ {
		if cyc.Seats[i] != uint8(i+1) {
			t.Fatalf("cycle seats = %v", cyc.Seats)
		}
		if res.Final[i] != uint8((i+1)%12+1) {
			t.Fatalf("final = %v", res.Final)
		}
	}
}

func TestTwelveRoundSingleElimination(t *testing.T) {
	var in Input
	in.SeatCount = 12
	for i := 1; i < 12; i++ {
		setChoices(&in, i, uint8(i))
	}
	res := Match(in)
	assertPermutation(t, 12, res)
	if res.RoundCount != 12 {
		t.Fatalf("round count = %d", res.RoundCount)
	}
	for i := 0; i < 12; i++ {
		if res.Final[i] != uint8(i+1) {
			t.Fatalf("final = %v", res.Final)
		}
		if res.Round[i] != uint8(i+1) {
			t.Fatalf("round = %v", res.Round)
		}
		if res.Rounds[i].CycleCount != 1 || res.Rounds[i].Cycles[0].Count != 1 {
			t.Fatalf("round %d cycles = %v", i+1, res.Rounds[i])
		}
	}
}

// Four-seat exhaustive enumeration. There are 16 ordered subsets of the
// other three seats for each of four people: 16^4 = 65,536 profiles.
var fourSeatPatterns = [16][3]uint8{
	{0, 0, 0},
	{1, 0, 0},
	{2, 0, 0},
	{3, 0, 0},
	{1, 2, 0},
	{1, 3, 0},
	{2, 1, 0},
	{2, 3, 0},
	{3, 1, 0},
	{3, 2, 0},
	{1, 2, 3},
	{1, 3, 2},
	{2, 1, 3},
	{2, 3, 1},
	{3, 1, 2},
	{3, 2, 1},
}

var fourSeatPatternCounts = [16]uint8{0, 1, 1, 1, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3}

func fillFourSeatChoices(seat uint8, code int) ([MaxChoices]uint8, uint8) {
	var out [MaxChoices]uint8
	var others [3]uint8
	k := 0
	for s := uint8(1); s <= 4; s++ {
		if s != seat {
			others[k] = s
			k++
		}
	}
	count := int(fourSeatPatternCounts[code])
	for i := 0; i < count; i++ {
		out[i] = others[int(fourSeatPatterns[code][i])-1]
	}
	return out, uint8(count)
}

// TestFourSeatExhaustiveDigest walks every four-seat profile, checks the
// allocation invariants, and prints a polynomial digest of every final seat,
// round, and round count. The Go verifier test uses the same enumeration and
// digest, so the two independent implementations can be compared without a
// 65,536-row fixture.
func TestFourSeatExhaustiveDigest(t *testing.T) {
	h := uint64(7)
	for c0 := 0; c0 < 16; c0++ {
		for c1 := 0; c1 < 16; c1++ {
			for c2 := 0; c2 < 16; c2++ {
				for c3 := 0; c3 < 16; c3++ {
					var in Input
					in.SeatCount = 4
					ch0, ct0 := fillFourSeatChoices(1, c0)
					ch1, ct1 := fillFourSeatChoices(2, c1)
					ch2, ct2 := fillFourSeatChoices(3, c2)
					ch3, ct3 := fillFourSeatChoices(4, c3)
					in.Choices[0], in.Counts[0] = ch0, ct0
					in.Choices[1], in.Counts[1] = ch1, ct1
					in.Choices[2], in.Counts[2] = ch2, ct2
					in.Choices[3], in.Counts[3] = ch3, ct3
					res := Match(in)
					assertPermutation(t, 4, res)
					for i := 0; i < 4; i++ {
						if res.Final[i] != uint8(i+1) {
							found := false
							for c := 0; c < int(in.Counts[i]); c++ {
								if in.Choices[i][c] == res.Final[i] {
									found = true
								}
							}
							if !found {
								t.Fatalf("moved without consent: profile %d,%d,%d,%d seat %d final %d",
									c0, c1, c2, c3, i+1, res.Final[i])
							}
						}
						h = (h*131 + uint64(res.Final[i])) % 1000000007
						h = (h*131 + uint64(res.Round[i])) % 1000000007
					}
					h = (h*131 + uint64(res.RoundCount)) % 1000000007
					h = (h*131 + 17) % 1000000007
				}
			}
		}
	}
	println("four-seat digest:", h)
	if h == 0 {
		t.Fatal("impossible digest")
	}
}
