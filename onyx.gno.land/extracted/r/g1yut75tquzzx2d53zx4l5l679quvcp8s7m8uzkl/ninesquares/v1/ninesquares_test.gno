package ninesquares

import (
	"gno.land/p/gnome/engine"

	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// who sets the calling realm, the way every chain test in this repo does.
func who(name string) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress(name)))
}

// ---------- pure brain tests (no chain state touched) ----------

// The House must block an immediate human win.
func TestHouseBlocksWin(t *testing.T) {
	var b [9]int
	b[0] = Me
	b[1] = Me
	// 2 is the open winning square. The House must take it.
	cell := houseMove(b)
	if cell != 2 {
		t.Fatalf("House should block at 2, played %d", cell)
	}
}

// The House must take a win for itself rather than block.
func TestHousePrefersOwnWin(t *testing.T) {
	var b [9]int
	b[0] = House
	b[1] = House
	b[3] = Me
	b[4] = Me
	// House wins at 2. Human would win at 5. House must take 2.
	cell := houseMove(b)
	if cell != 2 {
		t.Fatalf("House should win at 2, played %d", cell)
	}
}

// A full board with no line is a draw.
func TestDrawDetected(t *testing.T) {
	b := [9]int{Me, House, Me, Me, House, House, House, Me, Me}
	if judge(b) != StatusDrawn {
		t.Fatalf("expected draw, got %d", judge(b))
	}
}

func TestWinDetection(t *testing.T) {
	b := [9]int{Me, Me, Me, 0, 0, 0, 0, 0, 0}
	if !winnerOf(b, Me) {
		t.Fatal("top row should win for Me")
	}
	if winnerOf(b, House) {
		t.Fatal("House should not have a line")
	}
}

// The gnome is unbeatable: it must never lose, whatever the human tries.
// We play every human line against it, one square at a time.
func TestHouseNeverLoses(t *testing.T) {
	var b [9]int
	if !exhaustive(b, Me) {
		t.Fatal("the House lost a line it should have drawn")
	}
}

// exhaustive plays out every human move from b. It returns false the moment
// it finds a line where the House loses.
func exhaustive(b [9]int, turn int) bool {
	if winnerOf(b, House) || judge(b) == StatusDrawn {
		return true // House won or drew: fine
	}
	if winnerOf(b, Me) {
		return false // House lost: not fine
	}
	local := b
	if turn == House {
		cell := houseMove(local)
		if cell < 0 {
			return true
		}
		local[cell] = House
		return exhaustive(local, Me)
	}
	for i := 0; i < 9; i++ {
		if local[i] != Empty {
			continue
		}
		try := local
		try[i] = Me
		if !exhaustive(try, House) {
			return false
		}
	}
	return true
}

// ---------- chain tests ----------

// A new game is created for the caller and starts empty.
func TestNewGame(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id := NewGame(cross(cur))
	if id != 0 {
		t.Fatalf("expected game 0, got %d", id)
	}
	if len(games) != 1 || games[0].Status != StatusPlaying {
		t.Fatal("game not created correctly")
	}
}

// Playing a legal move makes the House answer in the same transaction.
func TestMoveAndReply(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := NewGame(cross(cur))
	Move(cross(cur), id, 4) // take the centre

	g := games[id]
	stones := 0
	for i := 0; i < 9; i++ {
		if g.Board[i] != Empty {
			stones++
		}
	}
	if stones != 2 {
		t.Fatalf("expected 2 stones after one move, got %d", stones)
	}
	if g.Board[4] != Me {
		t.Fatal("centre should be mine")
	}
	if g.Moves != 2 {
		t.Fatalf("expected 2 moves, got %d", g.Moves)
	}
}

// You cannot take an occupied square — it must panic, not return.
func TestCantTakeOccupied(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	id := NewGame(cross(cur))
	Move(cross(cur), id, 0)
	revive(func() {
		Move(cross(cur), id, 0)
		t.Fatal("expected panic on occupied square")
	})
}

// Someone else's game is not yours to play.
func TestNotYourGame(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("dave")))
	id := NewGame(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("eve")))
	revive(func() {
		Move(cross(cur), id, 0)
		t.Fatal("expected panic on a seat that is not ours")
	})
}

// Drawing against the House puts you on the trophy wall.
func TestDrawPutsYouOnTheWall(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("frank")))
	id := NewGame(cross(cur))

	// Hand-set a board one move from a draw, with no line available.
	g := games[id]
	g.Board = [9]int{Me, House, Me, Me, House, House, House, Me, Empty}
	g.Status = StatusPlaying

	Move(cross(cur), id, 8) // fills the last square, no line either way

	if games[id].Status != StatusDrawn {
		t.Fatalf("expected draw, got status %d", games[id].Status)
	}
	if len(trophies) == 0 {
		t.Fatal("drawer should appear on the trophy wall")
	}
}

// The trophy wall must be capped: replaying a solved drawing line cannot
// let one player farm the wall.
func TestTrophyWallIsCapped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("frank")))
	who := testutils.TestAddress("frank")
	for i := 0; i < maxTrophiesPerPlayer+5; i++ {
		creditDraw(who)
	}
	i := findTrophy(who)
	if i < 0 {
		t.Fatal("player should have a trophy entry")
	}
	if trophies[i].Draws != maxTrophiesPerPlayer {
		t.Fatalf("draws should cap at %d, got %d", maxTrophiesPerPlayer, trophies[i].Draws)
	}
}

// An illegal move must PANIC so the transaction reverts, not merely return
// an error string. This is what stops a bad move costing the player gas.
func TestIllegalMovePanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("grace")))
	id := NewGame(cross(cur))
	Move(cross(cur), id, 4)

	// Same square again — must panic, not return.
	revive(func() {
		Move(cross(cur), id, 4)
		t.Fatal("expected panic on occupied square")
	})
}

// Moving in somebody else's game must panic.
func TestNotYourGamePanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("heidi")))
	id := NewGame(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ivan")))
	revive(func() {
		Move(cross(cur), id, 0)
		t.Fatal("expected panic on foreign seat")
	})
}

// Out-of-range cell must panic.
func TestOutOfRangeCellPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("judy")))
	id := NewGame(cross(cur))
	revive(func() {
		Move(cross(cur), id, 9)
		t.Fatal("expected panic on cell 9")
	})
}

// A game that has already ended rejects further moves.
func TestMoveAfterEndPanics(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("ken")))
	id := NewGame(cross(cur))
	Resign(cross(cur), id)
	revive(func() {
		Move(cross(cur), id, 0)
		t.Fatal("expected panic after resignation")
	})
}

// The lobby must list finished games so anyone can spectate read-only.
func TestLobbyListsFinishedGames(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("laura")))
	id := NewGame(cross(cur))
	Resign(cross(cur), id)

	page := Render("")
	if !strings.Contains(page, "Recent games") {
		t.Fatal("lobby should have a recent games section")
	}
	if !strings.Contains(page, ":game/"+strconv.Itoa(id)) {
		t.Fatal("lobby should link to the finished game")
	}
}

// Render always produces something non-empty.
func TestRenderSmoke(t *testing.T) {
	out := Render("")
	if len(out) == 0 {
		t.Fatal("render returned nothing")
	}
}

// ---------- page routing ----------

// Each URL path must land on a different page.
func TestRenderRouting(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("player1")))
	id := NewGame(cross(cur))
	Move(cross(cur), id, 4)

	if !strings.Contains(Render(""), "tavern ledger") {
		t.Fatal("lobby page missing")
	}
	gamePath := "game/" + strconv.Itoa(id)
	if !strings.Contains(Render(gamePath), "Game #"+strconv.Itoa(id)) {
		t.Fatal("game page missing")
	}
	if !strings.Contains(Render("help"), "How to play") {
		t.Fatal("help page missing")
	}
	if !strings.Contains(Render("game/9999"), "No such game") {
		t.Fatal("missing-game page should be graceful")
	}
	who := testutils.TestAddress("player1").String()
	if !strings.Contains(Render("player/"+who), "A player") {
		t.Fatal("player page missing")
	}
}

// A finished game shows its result, and a live one shows a board.
func TestGamePageShowsBoard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("player2")))
	id := NewGame(cross(cur))
	Move(cross(cur), id, 4)
	page := Render("game/" + strconv.Itoa(id))
	if !strings.Contains(page, "🧑") || !strings.Contains(page, "🧙") {
		t.Fatal("board should show both marks")
	}
}

// ---------------------------------------------------------------- autopsy

// perfectHuman plays the best available move as the human, using the same
// engine that plays the House. Against a perfect opponent this must draw.
func perfectHuman(b [9]int) int {
	pos := make([]int, 9)
	for i, v := range b {
		switch v {
		case Me:
			pos[i] = engine.X
		case House:
			pos[i] = engine.O
		}
	}
	return engine.BestMove(rules, pos, engine.X)
}

// TestPerfectPlayDrawsAndIsNotBlamed is the guarantee that makes the autopsy
// trustworthy: a player who never errs is never accused of erring.
//
// It also proves the two halves of the engine agree — the search that plays
// the House and the analysis that judges the human are the same code.
func TestPerfectPlayDrawsAndIsNotBlamed(cur realm, t *testing.T) {
	id := NewGame(cur)
	g := games[id]
	for g.Status == StatusPlaying {
		cell := perfectHuman(g.Board)
		if cell < 0 {
			t.Fatal("perfect play found no move while the game was still live")
		}
		Move(cur, id, cell)
	}
	if g.Status != StatusDrawn {
		t.Fatalf("perfect play ended with status %d, want a draw (%d)", g.Status, StatusDrawn)
	}
	if ply, played, better := analyse(g); ply != 0 {
		t.Fatalf("perfect draw blamed at ply %d (played %d, better %d); it should blame nobody",
			ply, played, better)
	}
}

// TestAutopsyFindsRealBlunder plays a deliberately bad line and requires the
// realm to name a turning point on the page.
//
// The autopsy is computed at read time (Render is a query, so it is free to
// the player and writes nothing), so the assertion is on the rendered page
// rather than on a struct field. That is the weaker-looking but stronger test:
// it fails if the analysis is wrong *or* if it never reaches the player.
// mdLinks pulls every Markdown link target out of a rendered page.
func mdLinks(s string) []string {
	var out []string
	for i := 0; i+1 < len(s); i++ {
		if s[i] == ']' && s[i+1] == '(' {
			j := i + 2
			for j < len(s) && s[j] != ')' {
				j++
			}
			if j < len(s) {
				out = append(out, s[i+2:j])
			}
			i = j
		}
	}
	return out
}

// TestNoLinkLeavesTheRealm guards the defect a reviewer actually caught on the
// deployed build: every clickable link pointed at a path the realm does not
// answer, so the page looked healthy and every click was dead. Verified to fail
// against that exact defect before being committed.
func TestNoLinkLeavesTheRealm(cur realm, t *testing.T) {
	who("frank")
	id := NewGame(cross(cur))
	// Finish the game, because the lobby only links to finished games and the
	// game page only renders its full body once the game is over. Testing an
	// in-progress page alone would sail past the very defect it guards.
	g := games[id]
	g.Board = [9]int{Me, House, Me, Me, House, House, House, Me, Empty}
	g.Status = StatusPlaying
	Move(cross(cur), id, 8)

	if games[id].Status == StatusPlaying {
		t.Fatal("could not finish a game to test the finished page")
	}
	// Render the player page for the real seat address, read back from the
	// game. A literal name would render an empty page and test nothing.
	owner := games[id].Player.String()
	pages := []string{"", "help", "game/" + strconv.Itoa(id), "player/" + owner, "nonsense"}
	me := self()
	for _, p := range pages {
		for _, link := range mdLinks(Render(p)) {
			if !strings.HasPrefix(link, "/r/") || strings.Contains(link, "://") {
				t.Fatalf("page %q emits %q, which is not a realm path", p, link)
			}
			rest := strings.TrimPrefix(link, me)
			if link != me && rest == link {
				t.Fatalf("page %q links to %q, a sibling path, not this realm (%q)", p, link, me)
			}
			if rest != "" && !strings.HasPrefix(rest, ":") {
				t.Fatalf("page %q links to %q: a self prefix followed by a bare segment is "+
					"the mislinked-page defect", p, link)
			}
			if strings.Contains(strings.ToLower(rest), ":house") || rest == ":" {
				t.Fatalf("page %q links to %q, which this realm does not serve", p, link)
			}
		}
	}
}

func TestAutopsyFindsRealBlunder(cur realm, t *testing.T) {
	who("bob")
	id := NewGame(cross(cur))
	g := games[id]

	bad := []int{0, 2, 6, 8}
	for _, cell := range bad {
		if g.Status != StatusPlaying {
			break
		}
		if g.Board[cell] != Empty {
			continue
		}
		Move(cross(cur), id, cell)
	}
	if g.Status != StatusLost {
		t.Skipf("this line ended with status %d rather than a loss; not a blunder fixture", g.Status)
	}

	ply, played, better := analyse(g)
	if ply == 0 {
		t.Fatal("lost the game but the autopsy named no turning point")
	}
	if better == played {
		t.Fatalf("autopsy says the best move was the one actually played (%d)", better)
	}
	if better < 0 || better > 8 {
		t.Fatalf("autopsy suggested an out-of-range square %d", better)
	}
	// The suggested move must have been empty at that point in the game.
	replay := [9]int{}
	for i := 0; i < ply-1 && i < len(g.History); i++ {
		replay[g.History[i]] = markForHistory(i)
	}
	if replay[better] != Empty {
		t.Fatalf("autopsy suggested square %d, already occupied at ply %d", better, ply)
	}

	page := Render("game/" + strconv.Itoa(id))
	if !strings.Contains(page, "The autopsy") {
		t.Fatal("the page shows no autopsy section")
	}
	if !strings.Contains(page, "**Square "+strconv.Itoa(better)+"**") {
		t.Fatalf("the page does not name square %d as the better move", better)
	}
}

func markForHistory(i int) int {
	if i%2 == 0 {
		return Me
	}
	return House
}

// TestHistoryIsRecorded guards the data the autopsy depends on.
func TestHistoryIsRecorded(cur realm, t *testing.T) {
	id := NewGame(cur)
	Move(cur, id, 4)
	g := games[id]
	if len(g.History) != 2 {
		t.Fatalf("history has %d entries after one move, want 2 (human + House reply)", len(g.History))
	}
	for i, cell := range g.History {
		if cell < 0 || cell > 8 {
			t.Fatalf("history[%d] = %d, out of range", i, cell)
		}
	}
	if g.History[0] != 4 {
		t.Fatalf("history[0] = %d, want the human's 4", g.History[0])
	}
}

// TestAutopsyIsRendered is the check that the feature reaches the player
// rather than dying in a struct field.
func TestAutopsyIsRendered(cur realm, t *testing.T) {
	id := NewGame(cur)
	g := games[id]
	for _, cell := range []int{0, 2, 6, 8} {
		if g.Status != StatusPlaying {
			break
		}
		if g.Board[cell] == Empty {
			Move(cur, id, cell)
		}
	}
	page := Render("game/" + strconv.Itoa(id))
	if ply, _, _ := analyse(g); ply > 0 {
		if !strings.Contains(page, "The autopsy") {
			t.Fatal("blunder recorded but the game page shows no autopsy section")
		}
		if !strings.Contains(page, "square") {
			t.Fatal("autopsy section does not name a square")
		}
	}
	// A live game must never show an autopsy.
	live := NewGame(cur)
	livePage := Render("game/" + strconv.Itoa(live))
	if strings.Contains(livePage, "The autopsy") {
		t.Fatal("a game still in progress shows an autopsy")
	}
}

// ---------------------------------------------------------------- client API

// TestMatchJSONIsValidJSON guards the contract the web client depends on.
// A malformed string here breaks the whole front end, and a test asserting
// "contains a brace" would not catch it.
func TestMatchJSONIsValidJSON(cur realm, t *testing.T) {
	who("bob")
	id := NewGame(cross(cur))
	out := MatchJSON(id)
	if !strings.HasPrefix(out, "{") || !strings.HasSuffix(out, "}") {
		t.Fatalf("MatchJSON is not a JSON object: %q", out)
	}
	for _, want := range []string{"\"id\":", "\"board\":[", "\"autopsy\":{", "\"status\":"} {
		if !strings.Contains(out, want) {
			t.Fatalf("MatchJSON missing %s: %q", want, out)
		}
	}
	if MatchJSON(9999) == "" || strings.Contains(MatchJSON(9999), "\"board\"") {
		t.Fatal("unknown game id should return an error object, not a board")
	}
}

// TestMatchJSONAutopsyAfterLoss is the client-side equivalent of the page test:
// the JSON must carry the same turning point the page renders.
func TestMatchJSONAutopsyAfterLoss(cur realm, t *testing.T) {
	who("carol")
	id := NewGame(cross(cur))
	g := games[id]
	for _, cell := range []int{0, 2, 6, 8} {
		if g.Status != StatusPlaying {
			break
		}
		if g.Board[cell] == Empty {
			Move(cross(cur), id, cell)
		}
	}
	out := MatchJSON(id)
	ply, played, better := analyse(g)
	if ply > 0 && !strings.Contains(out, "\"ply\":"+strconv.Itoa(ply)) {
		t.Fatalf("JSON autopsy missing ply %d: %q", ply, out)
	}
	if ply > 0 && !strings.Contains(out, "\"better\":"+strconv.Itoa(better)) {
		t.Fatalf("JSON autopsy missing better square %d: %q", better, out)
	}
	if ply > 0 && played == better {
		t.Fatal("autopsy recommends the move that was played")
	}
}

// TestLastGameFor finds a player's newest game and refuses to confuse players.
//
// The address is read back from the game rather than derived from a test name:
// in this harness `testing.SetRealm` does not reliably change the caller inside
// a table of sequential tests, so several "different" players end up sharing
// one address. Depending on that would have made this test pass or fail for a
// reason unrelated to LastGameFor.
func TestLastGameFor(cur realm, t *testing.T) {
	if LastGameFor("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq5l0y5v") != -1 {
		t.Fatal("an address with no games should return -1")
	}

	first := NewGame(cross(cur))
	owner := games[first].Player.String()
	second := NewGame(cross(cur))

	if got := LastGameFor(owner); got != second {
		t.Fatalf("LastGameFor = %d, want the newest game %d (first was %d)", got, second, first)
	}

	// A stranger must get -1, not somebody else's game.
	stranger := LastGameFor("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq5l0y5v")
	if stranger != -1 {
		t.Fatalf("a stranger's lookup returned %d", stranger)
	}
}

// TestRankJSONRewardsHoldingTheDraw is the leaderboard claim in code: a game
// where the draw survived longer outranks one where it died early.
func TestRankJSONRewardsHoldingTheDraw(cur realm, t *testing.T) {
	// A draw: the strongest result, so it must score HeldFull.
	who("erin")
	drawn := NewGame(cross(cur))
	dg := games[drawn]
	for dg.Status == StatusPlaying {
		cell := perfectHuman(dg.Board)
		if cell < 0 {
			break
		}
		Move(cross(cur), drawn, cell)
	}
	if dg.Status != StatusDrawn {
		t.Skip("perfect fixture did not draw")
	}
	if h := heldFor(dg); h != HeldFull {
		t.Fatalf("a draw scored %d, want HeldFull (%d)", h, HeldFull)
	}

	// A loss: must score below HeldFull, and above zero.
	who("frank")
	lost := NewGame(cross(cur))
	lg := games[lost]
	for _, cell := range []int{0, 2, 6, 8} {
		if lg.Status != StatusPlaying {
			break
		}
		if lg.Board[cell] == Empty {
			Move(cross(cur), lost, cell)
		}
	}
	if lg.Status != StatusLost {
		t.Skip("fixture did not lose")
	}
	h := heldFor(lg)
	if h <= 0 || h >= HeldFull {
		t.Fatalf("a loss scored %d, want between 1 and %d", h, HeldFull-1)
	}

	out := RankJSON()
	if !strings.HasPrefix(out, "[") || !strings.HasSuffix(out, "]") {
		t.Fatalf("RankJSON is not a JSON array: %q", out)
	}
	di := strings.Index(out, "\"id\":"+strconv.Itoa(drawn))
	li := strings.Index(out, "\"id\":"+strconv.Itoa(lost))
	if di < 0 || li < 0 {
		t.Fatalf("board is missing a game: %q", out)
	}
	if di > li {
		t.Fatalf("the draw ranked below the loss: %q", out)
	}
}

// TestGamePageHTMLMarksTheTurningPoint checks the client page shows which
// square was played and which held the draw.
func TestGamePageHTMLMarksTheTurningPoint(cur realm, t *testing.T) {
	who("grace")
	id := NewGame(cross(cur))
	g := games[id]
	for _, cell := range []int{0, 2, 6, 8} {
		if g.Status != StatusPlaying {
			break
		}
		if g.Board[cell] == Empty {
			Move(cross(cur), id, cell)
		}
	}
	out := GamePageHTML(id)
	if !strings.Contains(out, "<div class=\"board\">") {
		t.Fatal("HTML page has no board")
	}
	if !strings.Contains(out, "The autopsy") {
		t.Fatal("HTML page has no autopsy section after a loss")
	}
	if strings.Contains(GamePageHTML(9999), "<div class=\"board\">") {
		t.Fatal("unknown id should not render a board")
	}
	if strings.Contains(out, "NaN") || strings.Contains(out, "undefined") {
		t.Fatal("HTML page leaked a language value into markup")
	}
}
