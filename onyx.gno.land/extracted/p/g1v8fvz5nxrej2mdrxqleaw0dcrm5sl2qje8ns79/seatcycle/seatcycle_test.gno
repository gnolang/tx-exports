package seatcycle

import "testing"

func TestRingVerification(t *testing.T) {
	seats := []Preference{{Wanted: 2, Revision: 5}, {Wanted: 3, Revision: 2}, {Wanted: 1, Revision: 9}}
	route := []int{1, 2, 3}
	revs := []uint64{5, 2, 9}
	if got := Check(seats, route, revs); got != "" { t.Fatal(got) }
	if got := Check(seats, route, []uint64{5, 2, 8}); got != "stale approval" { t.Fatal(got) }
	if got := Check(seats, []int{1, 2}, []uint64{5, 2}); got != "missing approval for next seat" { t.Fatal(got) }
	if got := Check(seats, []int{0, 1}, []uint64{0, 5}); got != "unknown seat" { t.Fatal(got) }
	if got := Check(seats, route, []uint64{5}); got != "invalid ring size" { t.Fatal(got) }
	seats[1].Redeemed = true
	if got := Check(seats, route, revs); got != "seat already checked in" { t.Fatal(got) }
}

func TestPairAndRepeatedSeat(t *testing.T) {
	seats := []Preference{{Wanted: 2}, {Wanted: 1}, {}, {}}
	if got := Check(seats, []int{1, 2}, []uint64{0, 0}); got != "" { t.Fatal(got) }
	if got := Check(seats, []int{1, 2, 1, 2}, []uint64{0, 0, 0, 0}); got != "seat repeated" { t.Fatal(got) }
}
