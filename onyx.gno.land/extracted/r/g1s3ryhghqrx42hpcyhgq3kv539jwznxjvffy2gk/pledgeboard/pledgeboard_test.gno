package pledgeboard

import (
	"strings"
	"testing"
)

const (
	alice = address("g1jqmf2pyw8zsddlp870smw0xgum3ghfksc9jahx")
	bob   = address("g1u7y667z64x2hln24k8vc9y0a2r9m9a7s0xh9rq")
)

func TestPledgeAndFulfill(t *testing.T) {
	id := addPledge(alice, "Ship my first Gno realm", "2026-12-10")
	if id != 0 {
		t.Fatalf("expected first pledge id 0, got %d", id)
	}
	if Count() != 1 {
		t.Fatalf("expected count 1, got %d", Count())
	}

	// Bob cannot fulfill Alice's pledge.
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("expected panic when a non-owner fulfills")
			}
		}()
		fulfillAs(bob, id)
	}()

	// Alice can.
	fulfillAs(alice, id)
	if DoneCount() != 1 {
		t.Fatalf("expected done count 1, got %d", DoneCount())
	}
}

func TestEmptyPledgePanics(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic on empty pledge text")
		}
	}()
	addPledge(alice, "   ", "2026-12-10")
}

func TestRender(t *testing.T) {
	addPledge(alice, "Render me", "2026-12-24")
	out := Render("")
	if !strings.Contains(out, "PledgeBoard") || !strings.Contains(out, "Render me") {
		t.Fatalf("board render missing content:\n%s", out)
	}
	one := Render("0")
	if !strings.Contains(one, "Pledge #0") {
		t.Fatalf("single render wrong:\n%s", one)
	}
}
