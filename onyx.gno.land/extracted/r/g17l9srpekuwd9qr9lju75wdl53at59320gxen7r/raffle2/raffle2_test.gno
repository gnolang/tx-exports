package raffle2

import (
	"strings"
	"testing"
)

var (
	addrA = address("g17l9srpekuwd9qr9lju75wdl53at59320gxen7r")
	addrB = address("g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s")
	addrC = address("g1a043wyxp8gj82apngv35fqh409q22hqweh40p6")
)

func TestSeedDependsOnTicketList(t *testing.T) {
	s1 := computeSeed(1000, []address{addrA, addrB})
	s2 := computeSeed(1000, []address{addrB, addrA})
	s3 := computeSeed(1001, []address{addrA, addrB})
	if s1 == s2 {
		t.Fatalf("seed must depend on ticket order")
	}
	if s1 == s3 {
		t.Fatalf("seed must depend on height")
	}
	if s1 < 0 || s2 < 0 || s3 < 0 {
		t.Fatalf("seed must be non-negative")
	}
	// Deterministic: same inputs, same seed.
	if computeSeed(1000, []address{addrA, addrB}) != s1 {
		t.Fatalf("seed must be deterministic")
	}
}

func TestWinnerIndexInRange(t *testing.T) {
	for _, seed := range []int64{0, 1, 7, 1730317, 9999999999} {
		got := winnerIndex(seed, 10)
		if got < 0 || got >= 10 {
			t.Fatalf("winnerIndex(%d, 10) = %d, out of range", seed, got)
		}
	}
}

func TestCountTickets(t *testing.T) {
	tickets = []address{addrA, addrB, addrA, addrA, addrC}
	if countTickets(addrA) != 3 {
		t.Fatalf("countTickets(A) = %d, want 3", countTickets(addrA))
	}
	if countTickets(addrB) != 1 {
		t.Fatalf("countTickets(B) = %d, want 1", countTickets(addrB))
	}
	tickets = nil
}

func TestRender(t *testing.T) {
	round = 0
	tickets = nil
	winners = nil
	res := Render("")
	if !strings.Contains(res, "Lucky Gnome Raffle v2") {
		t.Fatalf("Render() missing title")
	}
	if !strings.Contains(res, "Tickets sold: 0 / 10") {
		t.Fatalf("Render() = %q, want empty round", res)
	}
	tickets = []address{addrA, addrA}
	res = Render("")
	if !strings.Contains(res, "odds 20%") {
		t.Fatalf("Render() missing odds for 2 tickets: %q", res)
	}
	tickets = nil
}
