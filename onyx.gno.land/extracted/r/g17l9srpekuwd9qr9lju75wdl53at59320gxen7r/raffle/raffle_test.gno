package raffle

import (
	"strings"
	"testing"
)

func TestWinnerIndex(t *testing.T) {
	if got := winnerIndex(0, 10); got != 0 {
		t.Fatalf("winnerIndex(0, 10) = %d, want 0", got)
	}
	if got := winnerIndex(7, 10); got != 7 {
		t.Fatalf("winnerIndex(7, 10) = %d, want 7", got)
	}
	if got := winnerIndex(25, 10); got != 5 {
		t.Fatalf("winnerIndex(25, 10) = %d, want 5", got)
	}
	// Block heights are large; the index must always stay in range.
	for _, seed := range []int64{1730303, 1730317, 9999999999} {
		got := winnerIndex(seed, 10)
		if got < 0 || got >= 10 {
			t.Fatalf("winnerIndex(%d, 10) = %d, out of range", seed, got)
		}
	}
	if got := winnerIndex(1730317, 10); got != 7 {
		t.Fatalf("winnerIndex(1730317, 10) = %d, want 7", got)
	}
}

func TestFindTicket(t *testing.T) {
	a := address("g17l9srpekuwd9qr9lju75wdl53at59320gxen7r")
	b := address("g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s")
	tickets = []address{a}
	if got := findTicket(a); got != 0 {
		t.Fatalf("findTicket(a) = %d, want 0", got)
	}
	if got := findTicket(b); got != -1 {
		t.Fatalf("findTicket(b) = %d, want -1", got)
	}
	tickets = nil
}

func TestRender(t *testing.T) {
	round = 0
	tickets = nil
	winners = nil
	res := Render("")
	if !strings.Contains(res, "Lucky Gnome Raffle") {
		t.Fatalf("Render() missing title")
	}
	if !strings.Contains(res, "Tickets sold: 0 / 10") {
		t.Fatalf("Render() = %q, want empty round", res)
	}
	tickets = []address{address("g17l9srpekuwd9qr9lju75wdl53at59320gxen7r")}
	res = Render("")
	if !strings.Contains(res, "Tickets sold: 1 / 10") {
		t.Fatalf("Render() = %q, want 1 ticket", res)
	}
	tickets = nil
}
