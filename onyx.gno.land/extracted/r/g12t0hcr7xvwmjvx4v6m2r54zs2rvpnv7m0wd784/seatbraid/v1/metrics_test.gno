package seatbraid

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
)

func twelveRoster() string {
	var out string
	for i := 0; i < 12; i++ {
		if i > 0 {
			out += "\n"
		}
		out += testutils.TestAddress("seat" + ufmt.Sprintf("%d", i)).String()
		out += ",Label" + ufmt.Sprintf("%d", i)
	}
	return out
}

func createTwelve() {
	create(hostAddr, "twelve", "Twelve Seats", 130, twelveRoster())
}

func TestMetricsMaxRosterCreate(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	createTwelve()
	if got := Header(hostAddr, "twelve"); got != "seatbraid/v1|g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm|twelve|Twelve Seats|130|12|false|0" {
		t.Fatalf("header = %q", got)
	}
}

func TestMetricsMaxRanking(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	createTwelve()
	ex := exchanges.Get(exchangeKey(hostAddr, "twelve")).(exchange)
	actor := ex.Seats[0].Holder
	rank(actor, hostAddr, "twelve", 0, "2,3,4,5,6,7,8,9,10,11,12")
	row := SeatRow(hostAddr, "twelve", 1)
	if !stringsHas(row, "|2,3,4,5,6,7,8,9,10,11,12|1|0|0") {
		t.Fatalf("row = %q", row)
	}
}

func TestMetricsTwelveSeatCycle(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	createTwelve()
	for i := 1; i <= 12; i++ {
		next := i%12 + 1
		ex := exchanges.Get(exchangeKey(hostAddr, "twelve")).(exchange)
		actor := ex.Seats[i-1].Holder
		rank(actor, hostAddr, "twelve", 0, ufmt.Sprintf("%d", next))
	}
	testing.SetHeight(130)
	settle(hostAddr, "twelve")
	ex := exchanges.Get(exchangeKey(hostAddr, "twelve")).(exchange)
	if ex.RoundCount != 1 || ex.Rounds[0].CycleCount != 1 || ex.Rounds[0].Cycles[0].Count != 12 {
		t.Fatalf("rounds = %d cycles = %d", ex.RoundCount, ex.Rounds[0].CycleCount)
	}
	for i := 0; i < 12; i++ {
		want := uint8((i+1)%12 + 1)
		if ex.Seats[i].Assigned != want {
			t.Fatalf("seat %d assigned %d want %d", i+1, ex.Seats[i].Assigned, want)
		}
	}
}

func TestMetricsTwelveRoundElimination(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(100)
	createTwelve()
	for i := 2; i <= 12; i++ {
		ex := exchanges.Get(exchangeKey(hostAddr, "twelve")).(exchange)
		actor := ex.Seats[i-1].Holder
		rank(actor, hostAddr, "twelve", 0, ufmt.Sprintf("%d", i-1))
	}
	testing.SetHeight(130)
	settle(hostAddr, "twelve")
	ex := exchanges.Get(exchangeKey(hostAddr, "twelve")).(exchange)
	if ex.RoundCount != 12 {
		t.Fatalf("round count = %d", ex.RoundCount)
	}
	for i := 0; i < 12; i++ {
		if ex.Seats[i].Assigned != uint8(i+1) {
			t.Fatalf("seat %d assigned %d", i+1, ex.Seats[i].Assigned)
		}
		if ex.Seats[i].Round != uint8(i+1) {
			t.Fatalf("seat %d round %d", i+1, ex.Seats[i].Round)
		}
	}
}

func stringsHas(haystack, needle string) bool {
	if len(needle) == 0 {
		return true
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if haystack[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}
