// Package bingonight is the BingoNight realm: a tavern bingo game run by
// the chain itself. The organiser escrows a prize, players join free and
// receive cards nobody chose, numbers are drawn from drand beacons nobody
// can predict or rig, and the realm itself checks the winning claim and
// pays the pot, so not even the host can argue with a bingo.
//
// The realm owns custody and persistence. All game rules live in the pure
// package gno.land/p/g1ls4teamftmy79ap2ghnnaqntc2g79zjxj6cmpv/bingo and are
// unit-tested there; this file only verifies beacons (through the deployed
// drand/v0 package), moves coins, and renders pages.
//
// Coin handling follows the official atomicswap example in the Gno source
// tree: payable entry points accept direct user calls only (an intermediate
// realm could otherwise attach a phantom -send), sent coins are read with
// unsafe.OriginSend(), and payouts go through a BankerTypeRealmSend banker.
package bingonight

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1ls4teamftmy79ap2ghnnaqntc2g79zjxj6cmpv/bingo"
	drand "gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// games is the realm state: one entry per game, by id.
var (
	games   []*gameRecord
	gameSeq uint64
)

type gameRecord struct {
	id   uint64
	game *bingo.Game
}

// --- crossing functions (called by users via gnokey / gnoweb Actions) ---

// CreateGame opens a new bingo game and escrows the prize. Send the prize
// with the call (gnokey: -send <amount>ugnot); the full amount becomes the
// pot. startRound is the drand round the first draw will use: pick a round
// that has not been published yet, so nobody can know the draw order when
// the game opens. The caller is the organiser.
func CreateGame(cur realm, startRound uint64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can create a game")
	}
	prize := unsafe.OriginSend().AmountOf("ugnot")
	caller := string(cur.Previous().Address())
	id := gameSeq + 1
	g, err := bingo.NewGame(id, caller, prize, startRound)
	if err != "" {
		panic(err)
	}
	gameSeq = id
	games = append(games, &gameRecord{id: id, game: g})
	return id
}

// Join enters the caller into a game and deals their card. Joining is free
// and the card is derived from (game, caller): it cannot be chosen or
// re-rolled, and joining twice is rejected.
func Join(cur realm, gameID uint64) {
	rec := mustGame(gameID)
	caller := string(cur.Previous().Address())
	if _, err := rec.game.Join(caller); err != "" {
		panic(err)
	}
}

// DrawNext draws the next number. sigHex is the hex-encoded signature of
// the drand beacon for the game's next committed round (see
// api.drand.sh, chain 04f1e906...ec8c3). The realm verifies the beacon
// on-chain before drawing, so only the real beacon for that exact round is
// accepted. Anyone may call this once the beacon has landed.
func DrawNext(cur realm, gameID uint64, sigHex string) int {
	rec := mustGame(gameID)
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		panic("sigHex is not valid hex")
	}
	n, errStr := applyBeaconDraw(rec.game, sig)
	if errStr != "" {
		panic(errStr)
	}
	return n
}

// ClaimLine settles the game for the caller if their card holds a complete
// line. The realm re-derives the caller's card and checks the line against
// the drawn numbers itself; the first valid claim is paid the whole pot in
// the same transaction.
func ClaimLine(cur realm, gameID uint64) {
	rec := mustGame(gameID)
	caller := string(cur.Previous().Address())
	payout, err := rec.game.Claim(caller)
	if err != "" {
		panic(err)
	}
	payOut(cur, cur.Previous().Address(), payout)
}

// RefundPrize returns the escrowed prize to the organiser. Only possible
// once all 75 numbers have been drawn and nobody claimed the pot.
func RefundPrize(cur realm, gameID uint64) {
	rec := mustGame(gameID)
	caller := string(cur.Previous().Address())
	amount, err := rec.game.Refund(caller)
	if err != "" {
		panic(err)
	}
	payOut(cur, cur.Previous().Address(), amount)
}

// applyBeaconDraw is the DrawNext gate: the beacon must verify for exactly
// the round this game committed to next, then its randomness drives the
// draw. A beacon for another round, or a corrupted signature, is rejected.
func applyBeaconDraw(g *bingo.Game, sig []byte) (int, string) {
	round := g.NextRound()
	if !drand.Verify(round, sig) {
		return 0, "beacon does not verify for round " + strconv.FormatUint(round, 10)
	}
	return g.ApplyDraw(drand.Randomness(sig))
}

// payOut sends amount ugnot from this realm's package address to a user.
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// --- rendering (gnoweb pages) ---

// Render serves the realm's public pages:
//
//	""            list of games
//	"game/<id>"   one game: drawn board, player cards, winner state
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderIndex()
	case len(parts) == 2 && parts[0] == "game":
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# Not found\n\nBad game id."
		}
		rec := findGame(id)
		if rec == nil {
			return "# Not found\n\nNo such game."
		}
		return renderGame(rec)
	}
	return "# Not found"
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# BingoNight — bingo run by the chain itself\n\n")
	b.WriteString("The organiser escrows a prize. Players join free and receive cards nobody chose. " +
		"Numbers are drawn from drand beacons nobody can predict or rig, and the realm checks the winning claim itself.\n\n")
	if len(games) == 0 {
		b.WriteString("No games yet. Create the first one with the Actions tab.\n")
	}
	for _, rec := range games {
		g := rec.game
		b.WriteString("- [Game ")
		b.WriteString(strconv.FormatUint(rec.id, 10))
		b.WriteString("](game/")
		b.WriteString(strconv.FormatUint(rec.id, 10))
		b.WriteString(") — prize ")
		b.WriteString(strconv.FormatInt(g.Prize, 10))
		b.WriteString(" ugnot, ")
		b.WriteString(strconv.Itoa(len(g.Players)))
		b.WriteString(" players, ")
		b.WriteString(strconv.Itoa(g.DrawsMade()))
		b.WriteString(" drawn, ")
		b.WriteString(phaseName(g))
		b.WriteString("\n")
	}
	return b.String()
}

func phaseName(g *bingo.Game) string {
	switch g.Phase {
	case bingo.PhaseOpen:
		return "open for joining"
	case bingo.PhaseDrawing:
		return "drawing"
	default:
		if g.Refunded {
			return "ended, prize refunded"
		}
		return "ended, won by " + g.Winner
	}
}

func renderGame(rec *gameRecord) string {
	g := rec.game
	var b strings.Builder
	b.WriteString("# Game ")
	b.WriteString(strconv.FormatUint(rec.id, 10))
	b.WriteString("\n\nOrganiser: ")
	b.WriteString(g.Organiser)
	b.WriteString("\n\nPrize: ")
	b.WriteString(strconv.FormatInt(g.Prize, 10))
	b.WriteString(" ugnot\n\nStatus: ")
	b.WriteString(phaseName(g))
	if g.Phase != bingo.PhaseEnded {
		b.WriteString("\n\nNext draw uses drand round ")
		b.WriteString(strconv.FormatUint(g.NextRound(), 10))
	}
	b.WriteString("\n\n## Drawn numbers (")
	b.WriteString(strconv.Itoa(g.DrawsMade()))
	b.WriteString(" of 75)\n\n")
	if len(g.Drawn) == 0 {
		b.WriteString("None yet.\n")
	} else {
		parts := make([]string, len(g.Drawn))
		for i, n := range g.Drawn {
			parts[i] = letterOf(n) + strconv.Itoa(n)
		}
		b.WriteString(strings.Join(parts, " · "))
		b.WriteString("\n")
	}
	b.WriteString("\n## Players (")
	b.WriteString(strconv.Itoa(len(g.Players)))
	b.WriteString(")\n")
	if len(g.Players) == 0 {
		b.WriteString("\nNone yet. Join with the Actions tab.\n")
	}
	for _, p := range g.Players {
		card, _ := g.CardOf(p)
		b.WriteString("\n### ")
		b.WriteString(p)
		if g.Winner == p {
			b.WriteString(" — WINNER")
		}
		b.WriteString("\n\n")
		b.WriteString(renderCard(g, card))
	}
	return b.String()
}

// letterOf returns the bingo column letter of a number (B/I/N/G/O).
func letterOf(n int) string {
	return string("BINGO"[(n-1)/15])
}

// renderCard renders a card as a markdown table; drawn numbers are bold and
// the free centre is marked FREE.
func renderCard(g *bingo.Game, card bingo.Card) string {
	var b strings.Builder
	b.WriteString("| B | I | N | G | O |\n|---|---|---|---|---|\n")
	for row := 0; row < 5; row++ {
		b.WriteString("|")
		for col := 0; col < 5; col++ {
			n := card[row][col]
			switch {
			case n == 0:
				b.WriteString(" FREE |")
			case g.IsDrawn(n):
				b.WriteString(" **")
				b.WriteString(strconv.Itoa(n))
				b.WriteString("** |")
			default:
				b.WriteString(" ")
				b.WriteString(strconv.Itoa(n))
				b.WriteString(" |")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}

// --- internal helpers ---

func findGame(id uint64) *gameRecord {
	for _, rec := range games {
		if rec.id == id {
			return rec
		}
	}
	return nil
}

func mustGame(id uint64) *gameRecord {
	rec := findGame(id)
	if rec == nil {
		panic("no such game")
	}
	return rec
}
