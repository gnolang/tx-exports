package liarsdice

import (
	"testing"
)

func TestCheck(t *testing.T) {
	none := Bid{}
	cases := []struct {
		name  string
		prev  Bid
		next  Bid
		total int
		want  error
	}{
		{"open on 4s", none, Bid{3, 4}, 10, nil},
		{"open on 1s", none, Bid{2, 1}, 10, ErrOpenOnes},
		{"face 0", none, Bid{1, 0}, 10, ErrBadFace},
		{"face 7", none, Bid{1, 7}, 10, ErrBadFace},
		{"qty 0", none, Bid{0, 3}, 10, ErrBadQty},
		{"qty above table", none, Bid{11, 3}, 10, ErrTooMany},
		{"qty equal to table", none, Bid{10, 3}, 10, nil},

		{"more dice, lower face", Bid{3, 5}, Bid{4, 2}, 10, nil},
		{"same dice, higher face", Bid{3, 5}, Bid{3, 6}, 10, nil},
		{"same dice, same face", Bid{3, 5}, Bid{3, 5}, 10, ErrNotARaise},
		{"same dice, lower face", Bid{3, 5}, Bid{3, 4}, 10, ErrNotARaise},
		{"fewer dice", Bid{3, 5}, Bid{2, 6}, 10, ErrNotARaise},

		{"onto 1s, half rounded up", Bid{5, 3}, Bid{3, 1}, 10, nil},
		{"onto 1s, below half", Bid{5, 3}, Bid{2, 1}, 10, ErrOnesTooLow},
		{"onto 1s from even", Bid{4, 6}, Bid{2, 1}, 10, nil},
		{"onto 1s from one die", Bid{1, 2}, Bid{1, 1}, 10, nil},

		{"1s to more 1s", Bid{2, 1}, Bid{3, 1}, 10, nil},
		{"1s to same 1s", Bid{2, 1}, Bid{2, 1}, 10, ErrOnesNoRaise},

		{"off 1s, twice plus one", Bid{3, 1}, Bid{7, 5}, 10, nil},
		{"off 1s, only twice", Bid{3, 1}, Bid{6, 6}, 10, ErrOffOnes},
		{"off 1s, beyond table", Bid{5, 1}, Bid{11, 2}, 10, ErrTooMany},
	}
	for _, c := range cases {
		if got := Check(c.prev, c.next, c.total); got != c.want {
			t.Errorf("%s: Check(%v, %v, %d) = %v, want %v", c.name, c.prev, c.next, c.total, got, c.want)
		}
	}
}

func TestCount(t *testing.T) {
	hands := [][]int{
		{1, 4, 4, 6, 2},
		{3, 1, 4},
		{},
	}
	cases := map[int]int{1: 2, 2: 3, 3: 3, 4: 5, 5: 2, 6: 3}
	for face, want := range cases {
		if got := Count(hands, face); got != want {
			t.Errorf("Count(face %d) = %d, want %d", face, got, want)
		}
	}
	if !Holds(Bid{5, 4}, hands) || Holds(Bid{6, 4}, hands) {
		t.Error("Holds disagrees with Count for 4s")
	}
	if !Holds(Bid{2, 1}, hands) || Holds(Bid{3, 1}, hands) {
		t.Error("1s must count only themselves")
	}
}

func TestLowest(t *testing.T) {
	open := Lowest(Bid{}, 6)
	want := [7]int{0, 0, 1, 1, 1, 1, 1}
	if open != want {
		t.Errorf("opening Lowest = %v, want %v", open, want)
	}
	after := Lowest(Bid{3, 4}, 6)
	want = [7]int{0, 2, 4, 4, 4, 3, 3}
	if after != want {
		t.Errorf("Lowest after 3×4 = %v, want %v", after, want)
	}
	afterOnes := Lowest(Bid{3, 1}, 6)
	want = [7]int{0, 4, 0, 0, 0, 0, 0} // 7 dice are needed off 1s, the table has 6
	if afterOnes != want {
		t.Errorf("Lowest after 3×1 = %v, want %v", afterOnes, want)
	}
	topped := Lowest(Bid{6, 6}, 6)
	want = [7]int{0, 3, 0, 0, 0, 0, 0}
	if topped != want {
		t.Errorf("Lowest after 6×6 = %v, want %v", topped, want)
	}
}

func TestBidString(t *testing.T) {
	if (Bid{}).String() != "no bid" || (Bid{7, 4}).String() != "7×4" {
		t.Error("unexpected Bid.String")
	}
}
