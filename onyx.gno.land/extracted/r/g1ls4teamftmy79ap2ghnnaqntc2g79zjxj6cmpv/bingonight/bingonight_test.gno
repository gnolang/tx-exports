package bingonight

import (
	"encoding/hex"
	"testing"

	"gno.land/p/g1ls4teamftmy79ap2ghnnaqntc2g79zjxj6cmpv/bingo"
)

// The realm's game rules are the bingo package's rules; these tests cover
// the realm-side bookkeeping (game registry, rendering) and the DrawNext
// beacon gate, which is the realm's own security boundary. Coin movement is
// covered by the bingo tests plus the on-chain demo walkthrough, because
// `gno test` cannot move real coins without a banker test harness.

// Real drand evmnet beacon for round 1000, from the drand/v0 package's own
// shipped test vectors.
const fixtureSig1000 = "06fd5996329504d3a56b482d9222bf7205857d0a9559ddd216ca31a286f6a8cc0a120f021aac2f13553fb164f62bc3a5ca32c76dea88a777b39bcf3cac5fdbd6"

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func mustBingoGame(t *testing.T, startRound uint64) *bingo.Game {
	t.Helper()
	g, err := bingo.NewGame(1, "g1organiser", 50_000_000, startRound)
	if err != "" {
		t.Fatalf("NewGame: %s", err)
	}
	if _, err := g.Join("g1alice"); err != "" {
		t.Fatalf("Join: %s", err)
	}
	return g
}

func TestGameRegistry(t *testing.T) {
	g1 := mustBingoGame(t, 1000)
	g2 := mustBingoGame(t, 2000)
	games = nil
	gameSeq = 0
	gameSeq++
	games = append(games, &gameRecord{id: gameSeq, game: g1})
	gameSeq++
	games = append(games, &gameRecord{id: gameSeq, game: g2})

	if got := findGame(1); got == nil || got.game != g1 {
		t.Fatal("game 1 not found or wrong")
	}
	if got := findGame(2); got == nil || got.game != g2 {
		t.Fatal("game 2 not found or wrong")
	}
	if got := findGame(99); got != nil {
		t.Fatal("game 99 should not exist")
	}
}

func TestRenderPages(t *testing.T) {
	games = nil
	gameSeq = 0
	if out := Render(""); out == "" {
		t.Fatal("empty index render")
	}
	g := mustBingoGame(t, 1000)
	gameSeq++
	games = append(games, &gameRecord{id: gameSeq, game: g})
	out := Render("game/1")
	if out == "" {
		t.Fatal("empty game render")
	}
	if got := Render("game/99"); got == "" {
		t.Fatal("missing-game render should still return a page")
	}
	if got := Render("bogus"); got != "# Not found" {
		t.Fatalf("unexpected render for bad path: %q", got)
	}
}

// --- the beacon gate ---

func TestBeaconGateAcceptsRealBeacon(t *testing.T) {
	g := mustBingoGame(t, 1000)
	n, err := applyBeaconDraw(g, mustHex(fixtureSig1000))
	if err != "" {
		t.Fatalf("applyBeaconDraw: %s", err)
	}
	if n < 1 || n > 75 {
		t.Fatalf("drawn number %d out of range", n)
	}
	if g.DrawsMade() != 1 {
		t.Fatal("draw not recorded")
	}
}

func TestBeaconGateRejectsWrongRound(t *testing.T) {
	// The fixture is the genuine beacon for round 1000; this game committed
	// to round 1001 first, so the same genuine signature must be useless.
	g := mustBingoGame(t, 1001)
	if _, err := applyBeaconDraw(g, mustHex(fixtureSig1000)); err == "" {
		t.Fatal("beacon for the wrong round accepted")
	}
	if g.DrawsMade() != 0 {
		t.Fatal("a draw was recorded for a rejected beacon")
	}
}

func TestBeaconGateRejectsCorruptedSig(t *testing.T) {
	g := mustBingoGame(t, 1000)
	sig := mustHex(fixtureSig1000)
	sig[len(sig)-1] ^= 0xff
	if _, err := applyBeaconDraw(g, sig); err == "" {
		t.Fatal("corrupted beacon signature accepted")
	}
}

func TestBeaconGateRejectsTruncatedSig(t *testing.T) {
	g := mustBingoGame(t, 1000)
	sig := mustHex(fixtureSig1000)[:32]
	if _, err := applyBeaconDraw(g, sig); err == "" {
		t.Fatal("truncated beacon signature accepted")
	}
}

func TestBeaconGateRejectsReplay(t *testing.T) {
	g := mustBingoGame(t, 1000)
	sig := mustHex(fixtureSig1000)
	if _, err := applyBeaconDraw(g, sig); err != "" {
		t.Fatalf("first applyBeaconDraw: %s", err)
	}
	// The same beacon a second time: the game has moved on to round 1001.
	if _, err := applyBeaconDraw(g, sig); err == "" {
		t.Fatal("replayed beacon accepted")
	}
}
