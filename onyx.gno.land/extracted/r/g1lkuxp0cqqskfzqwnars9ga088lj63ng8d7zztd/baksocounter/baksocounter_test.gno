package baksocounter

import (
	"strings"
	"testing"
)

// Note: payable paths (Order, TipCook) require a direct EOA user call
// (IsUserCall), which the unit-test realm cannot impersonate. Those paths
// are proven live on the Onyx testnet instead; see README "Live proof".
// Everything below exercises the state machine, loyalty card, ratings and
// rendering that sit behind those entry points.

func TestMenuSeeded(t *testing.T) {
	if MenuCount() != 7 {
		t.Fatalf("expected 7 seeded dishes, got %d", MenuCount())
	}
	if menu[0].Name != "Bakso Biasa" || menu[0].PriceUgnot != 500000 {
		t.Fatalf("first dish wrong: %+v", menu[0])
	}
	if !IsOpen() {
		t.Fatal("stall should start open")
	}
}

func TestFmtGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0"}, {50000, "0.05"}, {500000, "0.5"}, {1000000, "1"},
		{1200000, "1.2"}, {1234567, "1.234567"}, {100000000, "100"},
	}
	for _, c := range cases {
		if got := fmtGNOT(c.in); got != c.want {
			t.Fatalf("fmtGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestEscNeutralisesMarkdown(t *testing.T) {
	got := esc("# hi [x](y) <script> *bold* | pipe")
	for _, bad := range []string{"\\#", "\\[", "\\<", "\\*", "\\|"} {
		if !strings.Contains(got, bad) {
			t.Fatalf("esc missing escape %q in %q", bad, got)
		}
	}
	for _, bad := range []string{"[x](y)", "<script>"} {
		if strings.Contains(got, bad) {
			t.Fatalf("esc left %q unescaped in %q", bad, got)
		}
	}
}

func TestFreeBowlRedeemAndCancelRefundsStamps(cur realm, t *testing.T) {
	me := whoAmI(cross(cur))
	reg := regularFor(me)
	reg.Stamps = stampsForFree

	id := RedeemFreeBowl(cross(cur), 2, "less spicy please")
	if StampsOf(me) != 0 {
		t.Fatalf("stamps not spent: %d", StampsOf(me))
	}
	o := orders[id-1]
	if !o.FreeBowl || o.TotalUgnot != 0 || o.Status != StatusQueued {
		t.Fatalf("free order wrong: %+v", o)
	}
	if QueueLength() < 1 {
		t.Fatal("free bowl should join the queue")
	}

	CancelOrder(cross(cur), id)
	if StampsOf(me) != stampsForFree {
		t.Fatalf("cancel should refund stamps, got %d", StampsOf(me))
	}
	if orders[id-1].Status != StatusCancelled {
		t.Fatal("order should be cancelled")
	}
}

func TestRateServedOrderOnce(cur realm, t *testing.T) {
	me := whoAmI(cross(cur))
	id := placeOrder(me, &menu[1], 1, 800000, false, "")
	orders[id-1].Status = StatusServed // simulate the cook serving it

	Rate(cross(cur), id, 5, "broth is rich, meatballs bouncy")
	if !orders[id-1].Rated || orders[id-1].Stars != 5 {
		t.Fatal("rating not recorded")
	}
	if ratingCount != 1 || ratingSum != 5 {
		t.Fatalf("rating aggregates wrong: sum=%d count=%d", ratingSum, ratingCount)
	}
}

func TestRenderPages(t *testing.T) {
	home := Render("")
	for _, want := range []string{"Bakso Counter", "Bakso Urat", "How to order", "10 stamps"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q", want)
		}
	}
	for _, page := range []string{"queue", "regulars", "reviews", "order/1", "nonsense"} {
		if Render(page) == "" {
			t.Fatalf("render %q empty", page)
		}
	}
}
