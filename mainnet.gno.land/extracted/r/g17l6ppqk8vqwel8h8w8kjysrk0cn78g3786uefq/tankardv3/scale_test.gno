package tankardv3

import (
	"strconv"
	"strings"
	"testing"
)

// TestBoardScale answers a question the realm cannot dodge as it grows: the
// board renders every market in a single call, and a qeval has a gas budget.
// It builds 200 markets with money on both sides, measures the two read paths,
// then grows the board to 500 and measures again, so the cost curve is visible
// rather than assumed.
//
// The assertion is about the shape, not today's byte counts: reading the board
// has to stay roughly linear in the number of markets, and one read has to stay
// inside a size the app can fetch in a page load. A change that makes the board
// quadratic fails here before a user finds it.
func TestBoardScale(cur realm, t *testing.T) {
	build := func(n int) {
		for i := 0; i < n; i++ {
			mid := openMarket(cur, t, 600)
			betAs(cur, alice, mid, 0, 100000)
			betAs(cur, bob, mid, 1, 150000)
		}
	}

	// Other tests in this package may have created markets already, so the
	// board is measured by how much this test adds, not by an absolute count.
	base := MarketCount()
	build(200)
	if got := MarketCount(); got != base+200 {
		t.Fatalf("expected %d markets, got %d", base+200, got)
	}
	board200 := BoardJSON()
	render200 := Render("")
	if !strings.HasPrefix(board200, `{"markets":[`) {
		t.Fatalf("board is not the JSON object the app reads: %.60s", board200)
	}
	if !strings.Contains(board200, `"count":`+strconv.Itoa(base+200)) {
		t.Fatalf("board does not report %d markets", base+200)
	}
	if !strings.Contains(render200, "Tankard") {
		t.Fatalf("gnoweb render lost its heading")
	}

	build(300)
	if got := MarketCount(); got != base+500 {
		t.Fatalf("expected %d markets, got %d", base+500, got)
	}
	board500 := BoardJSON()
	render500 := Render("")
	if !strings.Contains(board500, `"count":`+strconv.Itoa(base+500)) {
		t.Fatalf("board does not report %d markets", base+500)
	}

	t.Logf("200 markets: board %d bytes, render %d bytes", len(board200), len(render200))
	t.Logf("500 markets: board %d bytes, render %d bytes", len(board500), len(render500))
	t.Logf("growth for 2.5x the markets: board x%.2f, render x%.2f",
		float64(len(board500))/float64(len(board200)), float64(len(render500))/float64(len(render200)))

	// Linear growth would be 2.5x; anything at or above 6x means a term is
	// quadratic (each market re-reading every other market, for example).
	if len(board500) > 6*len(board200) {
		t.Fatalf("board grew %.2fx for 2.5x the markets: not linear", float64(len(board500))/float64(len(board200)))
	}
	if len(render500) > 6*len(render200) {
		t.Fatalf("render grew %.2fx for 2.5x the markets: not linear", float64(len(render500))/float64(len(render200)))
	}
	// A single read has to stay fetchable. 500 markets is 30x today's board.
	if len(board500) > 8_000_000 {
		t.Fatalf("board JSON is %d bytes at 500 markets, too large for one read", len(board500))
	}
}
