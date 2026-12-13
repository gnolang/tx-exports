// Package hall is the Duel's one floor room: a game of chess between the two seats.
// Player A plays white and moves first. Each move must land within the tier's move
// time plus a grace for signing and the block, measured in block time from the last
// move (or the acceptance, for the first). After that, the move is refused and the
// waiting player can claim the game. Nothing is hidden, so every run is open.
// The game ends on mate, a time claim, a resignation, or a draw, and the door then
// writes the winner to the record.
package hall

import (
	"strconv"
	"strings"
	"time"

	chainpkg "chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/duel/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/run/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/duel/lobby/v1"
)

const (
	worldName   = "Duel" // world:name
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/duel/hall/v1"
)

// game is one run's game. moves holds "uci|san|captured" per move.
// keys holds the positions since the last capture or pawn move, the current one last.
type game struct {
	pos     duel.Pos
	moves   []string
	keys    []string
	lastAt  int64 // block time, in Unix seconds, of the last move or of the acceptance
	offer   string
	winner  string
	how     string
	endedAt int64 // block height of the ending
}

var games avl.Tree

// Move plays the seat's move from one square to another, such as "e2" to "e4".
// promo is "q", "r", "b" or "n" on a promotion and empty otherwise.
// outcome is "moved", or "over" when the move ended the game.
// san is the move's text, with + for check and # for mate. captured is the taken piece's letter, or empty.
func Move(cur realm, runID int64, from, to, promo string) (outcome, san, captured, reason string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Move", "outcome", outcome, "reason", reason)
	}()
	caller := requireUser(cur)
	playerA, playerB, tierID, _ := readyRun(runID)
	seat := memberSeat(playerA, playerB, caller, "Only a member of this run can move.")
	g := loadGame(runID)
	if g.how != "" {
		panic("The game is over.")
	}
	if want := seatToMove(g.pos); seat != want {
		panic(turnRefusal(want))
	}
	now := time.Now().Unix()
	if now > closes(g, tierID) {
		panic("Too late. The move time and the grace have passed.")
	}
	fromSq, okFrom := duel.Square(from)
	toSq, okTo := duel.Square(to)
	if !okFrom || !okTo {
		panic("Name squares from a1 to h8.")
	}
	var promoKind byte
	switch promo {
	case "":
	case "q", "r", "b", "n":
		promoKind = promo[0]
	default:
		panic("Promote to a queen, rook, bishop or knight.")
	}
	legal := duel.Legal(g.pos)
	m, ok := duel.Find(legal, fromSq, toSq, promoKind)
	if !ok {
		if promoKind == 0 && duel.NeedsPromotion(legal, fromSq, toSq) {
			panic("Choose a piece to promote to.")
		}
		panic("That move is not legal.")
	}
	next := duel.Apply(g.pos, m)
	nextLegal := duel.Legal(next)
	san = duel.SAN(g.pos, m, legal, next, nextLegal)
	if m.Cap != 0 {
		captured = string(duel.Kind(m.Cap))
	}
	key := duel.Key(next, nextLegal)
	if next.Half == 0 {
		g.keys = []string{key}
	} else {
		g.keys = append(append([]string{}, g.keys...), key)
	}
	g.moves = append(append([]string{}, g.moves...), from+to+promo+"|"+san+"|"+captured)
	g.pos = next
	g.lastAt = now
	if g.offer != "" && g.offer != seat {
		// Moving answers the other player's offer.
		g.offer = ""
	}
	switch {
	case len(nextLegal) == 0 && duel.InCheck(next):
		finish(&g, seat, duel.HowMate)
	case len(nextLegal) == 0:
		finish(&g, "", duel.HowStalemate)
	case duel.Insufficient(next):
		finish(&g, "", duel.HowMaterial)
	case repeats(g.keys, key) >= 3:
		finish(&g, "", duel.HowRepetition)
	case next.Half >= 100:
		finish(&g, "", duel.HowFifty)
	}
	saveGame(runID, g)
	if g.how != "" {
		return "over", san, captured, ""
	}
	return "moved", san, captured, ""
}

// ClaimTime wins the game for the waiting player once the mover's time and grace have passed.
func ClaimTime(cur realm, runID int64) (outcome string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "ClaimTime", "outcome", outcome, "reason", "")
	}()
	caller := requireUser(cur)
	playerA, playerB, tierID, _ := readyRun(runID)
	seat := memberSeat(playerA, playerB, caller, "Only a member of this run can claim the game.")
	g := loadGame(runID)
	if g.how != "" {
		panic("The game is over.")
	}
	if seat == seatToMove(g.pos) {
		panic("Only the waiting player can claim the game.")
	}
	if time.Now().Unix() <= closes(g, tierID) {
		panic("The clock has not run out.")
	}
	finish(&g, seat, duel.HowTime)
	saveGame(runID, g)
	return "over"
}

// Resign gives the game to the other seat. Either seat may resign at any time.
func Resign(cur realm, runID int64) (outcome string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "Resign", "outcome", outcome, "reason", "")
	}()
	caller := requireUser(cur)
	playerA, playerB, _, _ := readyRun(runID)
	seat := memberSeat(playerA, playerB, caller, "Only a member of this run can resign.")
	g := loadGame(runID)
	if g.how != "" {
		panic("The game is over.")
	}
	finish(&g, otherSeat(seat), duel.HowResign)
	saveGame(runID, g)
	return "over"
}

// OfferDraw offers a draw. The offer stands until the other player moves or accepts.
func OfferDraw(cur realm, runID int64) (outcome string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "OfferDraw", "outcome", outcome, "reason", "")
	}()
	caller := requireUser(cur)
	playerA, playerB, _, _ := readyRun(runID)
	seat := memberSeat(playerA, playerB, caller, "Only a member of this run can offer a draw.")
	g := loadGame(runID)
	if g.how != "" {
		panic("The game is over.")
	}
	if g.offer == seat {
		panic("You have already offered a draw.")
	}
	if g.offer != "" {
		panic("The other player offered a draw. Accept it or make your move.")
	}
	g.offer = seat
	saveGame(runID, g)
	return "offered"
}

// AcceptDraw accepts the other player's standing offer.
func AcceptDraw(cur realm, runID int64) (outcome string) {
	defer func() {
		chainpkg.Emit("RunMove", "runID", strconv.FormatInt(runID, 10), "action", "AcceptDraw", "outcome", outcome, "reason", "")
	}()
	caller := requireUser(cur)
	playerA, playerB, _, _ := readyRun(runID)
	seat := memberSeat(playerA, playerB, caller, "Only a member of this run can accept a draw.")
	g := loadGame(runID)
	if g.how != "" {
		panic("The game is over.")
	}
	if g.offer == "" || g.offer == seat {
		panic("There is no draw offer to accept.")
	}
	finish(&g, "", duel.HowAgreed)
	saveGame(runID, g)
	return "over"
}

// Settle has nothing to settle. A duel never fails: a player out of time loses to a claim.
func Settle(cur realm, runID int64, reason string) {
	requireUser(cur)
	readyRun(runID)
	panic("A duel never fails. Claim the game on time instead.")
}

// Board is the whole game for the player app: the position, every move with what it took,
// the clock in block time, any draw offer, and the result.
func Board(runID int64) string {
	_, _, tierID, _ := readyRun(runID)
	g := loadGame(runID)
	move, grace := duel.Clock(tierID)
	var b strings.Builder
	b.WriteString(`{"fen":"` + duel.FEN(g.pos) + `","turn":"` + string(g.pos.Turn) + `"`)
	seat := ""
	if g.how == "" {
		seat = seatToMove(g.pos)
	}
	b.WriteString(`,"seat":"` + seat + `","check":` + flag(g.how == "" && duel.InCheck(g.pos)))
	b.WriteString(`,"moves":[`)
	for i, entry := range g.moves {
		parts := strings.Split(entry, "|")
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"uci":"` + parts[0] + `","san":"` + parts[1] + `","captured":"` + parts[2] + `"}`)
	}
	b.WriteString(`],"clock":{"move":` + itoa(move) + `,"grace":` + itoa(grace) +
		`,"since":` + itoa(g.lastAt) + `,"deadline":` + itoa(g.lastAt+move) +
		`,"closes":` + itoa(g.lastAt+move+grace) + `,"now":` + itoa(time.Now().Unix()) + `}`)
	b.WriteString(`,"drawOffer":"` + g.offer + `","result":`)
	if g.how == "" {
		b.WriteString("null}")
	} else {
		b.WriteString(`{"winner":"` + g.winner + `","how":"` + g.how + `","at":` + itoa(g.endedAt) + `}}`)
	}
	return b.String()
}

// Winner is the game's result: the winning seat, "a" or "b", or empty for a draw, and how it ended.
// Both are empty while the game is on.
func Winner(runID int64) (winner, how string) {
	readyRun(runID)
	g := loadGame(runID)
	return g.winner, g.how
}

// View is the floor contract's shared record. A duel has no misses and no hints,
// and its detail is the whole board.
func View(runID int64, floor int) (missA, missB, hintA, hintB int, atA, atB int64, key, detail string) {
	readyRun(runID)
	inFloor(floor)
	g := loadGame(runID)
	return 0, 0, 0, 0, g.endedAt, g.endedAt, "", Board(runID)
}

// Tally is the floor's misses and hints. A duel has neither.
func Tally(runID int64, floor int) (missA, missB, hintA, hintB int) {
	inFloor(floor)
	return 0, 0, 0, 0
}

// FloorDetail is the board read, as the floor contract names it.
func FloorDetail(runID int64, floor int) string {
	inFloor(floor)
	return Board(runID)
}

// Replay is the hub's account of the game so far.
func Replay(runID int64, floor int) string {
	_, _, _, _, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor != 1 {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run is not ready.\n"
	}
	g := loadGame(runID)
	text := strconv.Itoa(len(g.moves)) + " moves\n"
	line := ""
	for i, entry := range g.moves {
		san := strings.Split(entry, "|")[1]
		if i%2 == 0 {
			line += strconv.Itoa(i/2+1) + ". "
		}
		line += san + " "
	}
	if line != "" {
		text += "\n" + strings.TrimSpace(line) + "\n"
	}
	if g.how != "" {
		text += "\n" + resultLine(g) + "\n"
	}
	return text
}

// RoomLine is the hub's sentence for the game in play, with a button to it.
func RoomLine(runID int64) string {
	_, room := Stage(runID)
	if room != "duel" {
		return ""
	}
	_, _, tierID, _ := readyRun(runID)
	g := loadGame(runID)
	return moveLine(g, tierID) + "\n\n" +
		page.Buttons(page.Button(page.At(packagePath, strconv.FormatInt(runID, 10)), "Open the board", ""))
}

// moveLine says whose move it is and when it closes.
func moveLine(g game, tierID string) string {
	actor, colour := "Player A", "white"
	if seatToMove(g.pos) == run.SeatB {
		actor, colour = "Player B", "black"
	}
	line := "**Move " + strconv.Itoa(g.pos.Full) + ".** " + actor + " moves for " + colour + "."
	if duel.InCheck(g.pos) {
		line += " Check."
	}
	return line + " The move closes at " + clockTime(closes(g, tierID)) + "."
}

func clockTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("15:04:05 UTC on Jan 2")
}

// Scene is the game for a gnoweb page: the board, the moves and the result.
func Scene(runID int64, floor int) string {
	_, _, _, _, _, ready, exists := lobby.GetRun(runID)
	if !exists {
		return "Run does not exist.\n"
	}
	if floor != 1 {
		return "That floor is outside this tier.\n"
	}
	if !ready {
		return "This run has not started.\n"
	}
	g := loadGame(runID)
	out := "### The board\n\n" + boardTable(duel.FEN(g.pos)) + "Player A plays white (♔) and Player B plays black (♚).\n\n"
	out += "### Moves\n\n"
	if len(g.moves) == 0 {
		out += "No moves yet.\n\n"
	} else {
		var rows [][]string
		for i := 0; i < len(g.moves); i += 2 {
			white := strings.Split(g.moves[i], "|")[1]
			black := ""
			if i+1 < len(g.moves) {
				black = strings.Split(g.moves[i+1], "|")[1]
			}
			rows = append(rows, []string{strconv.Itoa(i/2 + 1), page.Text(white), page.Text(black)})
		}
		out += page.Table([]string{"#", "White", "Black"}, rows)
	}
	if g.how != "" {
		out += "**" + resultLine(g) + "**\n"
	}
	return out
}

// boardTable draws the position from white's side.
func boardTable(fen string) string {
	placement := strings.Split(fen, " ")[0]
	var rows [][]string
	for r, rank := range strings.Split(placement, "/") {
		row := []string{"**" + strconv.Itoa(8-r) + "**"}
		for _, c := range rank {
			if c >= '1' && c <= '8' {
				for i := 0; i < int(c-'0'); i++ {
					row = append(row, " ")
				}
				continue
			}
			row = append(row, pieceMark(c))
		}
		rows = append(rows, row)
	}
	return page.Table([]string{" ", "a", "b", "c", "d", "e", "f", "g", "h"}, rows)
}

func pieceMark(c rune) string {
	switch c {
	case 'K':
		return "♔"
	case 'Q':
		return "♕"
	case 'R':
		return "♖"
	case 'B':
		return "♗"
	case 'N':
		return "♘"
	case 'P':
		return "♙"
	case 'k':
		return "♚"
	case 'q':
		return "♛"
	case 'r':
		return "♜"
	case 'b':
		return "♝"
	case 'n':
		return "♞"
	case 'p':
		return "♟"
	default:
		return " "
	}
}

// Stage reports the open room: duel while the game is on, then finale.
// A duel never ends in failure, so it is never "ended".
func Stage(runID int64) (floor int, room string) {
	readyRun(runID)
	if loadGame(runID).how != "" {
		return 1, "finale"
	}
	return 1, "duel"
}

// Ended is never true. A game always has a result, even one lost on time.
func Ended(runID int64) (reason string, floor int, yes bool) {
	if _, _, _, _, _, _, exists := lobby.GetRun(runID); !exists {
		panic("Run does not exist.")
	}
	return "", 0, false
}

// Cleared is 1 once the game is over.
func Cleared(runID int64) int {
	if _, room := Stage(runID); room == "finale" {
		return 1
	}
	return 0
}

// Seal refuses: a duel is one game, played whole, so there is nothing to bank.
func Seal(cur realm, runID int64, floors int) {
	requireDoor(cur)
	panic("A duel is played whole. There is nothing to bank.")
}

// Kept is never set. A duel cannot be banked.
func Kept(runID int64) (floors int, yes bool) { return 0, false }

// RefuseKept has nothing to refuse. A duel cannot be banked.
func RefuseKept(runID int64) {}

// Untouched reports a game with no move yet.
func Untouched(runID int64, floor int) bool {
	readyRun(runID)
	inFloor(floor)
	return len(loadGame(runID).moves) == 0
}

// BankOpen is never true. There is no second floor to stop before.
func BankOpen(runID int64) (cleared int, yes bool) { return 0, false }

// BudgetExpired is never true. A duel has a move clock, not a block budget.
func BudgetExpired(runID int64, floor int) bool {
	readyRun(runID)
	inFloor(floor)
	return false
}

// SettleBankDeadline is never true, because there is no bank to settle.
func SettleBankDeadline(cur realm, runID int64) bool {
	requireDoor(cur)
	return false
}

// Points is 0. A duel ranks by wins, not points.
func Points(runID int64) int64 { return 0 }

// Floors is 1 in every tier. A run is one game.
func Floors(tierID string) int {
	duel.Clock(tierID)
	return 1
}

// Budget is 0 in every tier: there is no block budget.
func Budget(tierID string) int {
	duel.Clock(tierID)
	return 0
}

// PuzzleVersion names the rules.
func PuzzleVersion() string { return duel.Version() }

// Tiers is this kind's difficulty table.
func Tiers() string { return duel.Tiers() }

// Render explains the game, or shows one run's board when path is its number.
func Render(path string) string {
	prefix := strings.TrimSuffix(packagePath, "hall/v1")
	hub := prefix + "hub/v1"
	if path == "" {
		return rulesPage(prefix)
	}
	id, err := strconv.ParseInt(path, 10, 64)
	if err != nil || id < 1 || strconv.FormatInt(id, 10) != path {
		return missingRun(prefix)
	}
	_, _, tierID, _, _, ready, exists := lobby.GetRun(id)
	if !exists {
		return missingRun(prefix)
	}
	out := page.Trail(worldName+" runs", page.Web(hub), "Run "+path, page.At(hub, path), "Board") +
		"# " + worldName + " · run " + path + "\n\n"
	if !ready {
		return out + page.Alert(page.Note, "Not started", "This game has not started. "+page.Link("See the invitation", page.At(prefix+"lobby/v1", path))+".")
	}
	g := loadGame(id)
	if g.how != "" {
		out += page.Alert(page.Success, resultLine(g), "Either player opens the vault to write the result to the record.\n\n"+
			page.Button(page.At(prefix+"vault/v1", path), "Go to the vault", ""))
		return out + Scene(id, 1)
	}
	body := "Only that player's wallet can move. A move names two squares, such as e2 and e4, and a promotion piece (q, r, b or n) when a pawn reaches the last rank."
	if g.offer != "" {
		body += " " + seatName(g.offer) + " has offered a draw."
	}
	buttons := []string{page.Button(page.Help(packagePath, "Move", "runID", path), "Move", "")}
	if g.offer == "" {
		buttons = append(buttons, page.Button(page.Help(packagePath, "OfferDraw", "runID", path), "Offer a draw", "outline"))
	} else {
		buttons = append(buttons, page.Button(page.Help(packagePath, "AcceptDraw", "runID", path), "Accept the draw", "outline"))
	}
	if time.Now().Unix() > closes(g, tierID) {
		body += " The clock has run out, so the waiting player can claim the game."
		buttons = append(buttons, page.Button(page.Help(packagePath, "ClaimTime", "runID", path), "Claim on time", "warning"))
	}
	buttons = append(buttons, page.Button(page.Help(packagePath, "Resign", "runID", path), "Resign", "caution"))
	return out + page.Alert(page.Info, "Move "+strconv.Itoa(g.pos.Full)+": "+seatName(seatToMove(g.pos))+" to play",
		moveLine(g, tierID)+"\n\n"+body+"\n\n"+page.Buttons(buttons...)) + Scene(id, 1)
}

func seatName(seat string) string {
	if seat == run.SeatB {
		return "Player B"
	}
	return "Player A"
}

func rulesPage(prefix string) string {
	out := "# " + worldName + "\n\n" +
		"One game of chess between the two players. Player A plays white and moves first. " +
		"The usual rules hold: castling, en passant, promotion, check and mate, and draws by stalemate, too little material, " +
		"the same position three times, or fifty moves without a capture or a pawn move.\n\n" +
		"## The clock\n\n" +
		"Each move must land within the tier's move time, plus a short grace for signing and the block, counted in block time from the last move. " +
		"After that the move is refused, and the waiting player can claim the game. A player can also resign, or offer a draw that stands until the other player moves.\n\n"
	var rows [][]string
	for _, id := range []string{"gentle", "standard", "hard"} {
		move, grace := duel.Clock(id)
		rows = append(rows, []string{"**" + page.Tier(id) + "**", itoa(move) + " seconds", itoa(grace) + " seconds"})
	}
	out += page.Table([]string{"Tier", "Per move", "Grace"}, rows) +
		"A win is 2 points on the tier's table and a draw is 1.\n\n"
	return out + "Open a run's board by adding a colon and its number to this page's address, or " +
		page.Link("follow a game", page.Web(prefix+"hub/v1")) + ".\n\n" +
		page.Buttons(page.Button(page.Web(prefix+"lobby/v1"), "Start in the Lobby", ""))
}

func missingRun(prefix string) string {
	return "# Run not found\n\n" + page.Alert(page.Caution, "Run does not exist.", "Use a run number from the "+page.Link("Lobby", page.Web(prefix+"lobby/v1"))+".")
}

func finish(g *game, winner, how string) {
	g.winner = winner
	g.how = how
	g.offer = ""
	g.endedAt = runtime.ChainHeight()
}

func resultLine(g game) string {
	who := "A draw"
	if g.winner == run.SeatA {
		who = "Player A wins"
	} else if g.winner == run.SeatB {
		who = "Player B wins"
	}
	switch g.how {
	case duel.HowMate:
		return who + " by checkmate."
	case duel.HowTime:
		return who + " on time."
	case duel.HowResign:
		return who + " by resignation."
	case duel.HowAgreed:
		return who + " by agreement."
	case duel.HowStalemate:
		return who + " by stalemate."
	case duel.HowMaterial:
		return who + ": too little left to mate."
	case duel.HowRepetition:
		return who + ": the same position three times."
	default:
		return who + ": fifty moves without a capture or a pawn move."
	}
}

// closes is the last block time at which the side to move can still move.
func closes(g game, tierID string) int64 {
	move, grace := duel.Clock(tierID)
	return g.lastAt + move + grace
}

func repeats(keys []string, key string) int {
	n := 0
	for _, k := range keys {
		if k == key {
			n++
		}
	}
	return n
}

func seatToMove(p duel.Pos) string {
	if p.Turn == duel.White {
		return run.SeatA
	}
	return run.SeatB
}

func otherSeat(seat string) string {
	if seat == run.SeatA {
		return run.SeatB
	}
	return run.SeatA
}

func memberSeat(playerA, playerB, caller address, refusal string) string {
	seat, ok := run.SeatOf(playerA, playerB, caller)
	if !ok {
		panic(refusal)
	}
	return seat
}

func loadGame(runID int64) game {
	if g, ok := games.Get(strconv.FormatInt(runID, 10)).(game); ok {
		return g
	}
	start := duel.Start()
	since, _ := lobby.AcceptedTime(runID)
	return game{pos: start, keys: []string{duel.Key(start, nil)}, lastAt: since}
}

func saveGame(runID int64, g game) {
	games.Set(strconv.FormatInt(runID, 10), g)
}

func readyRun(runID int64) (playerA, playerB address, tierID string, split bool) {
	var ready, exists bool
	playerA, playerB, tierID, split, _, ready, exists = lobby.GetRun(runID)
	if !exists {
		panic("Run does not exist.")
	}
	if !ready {
		panic("This run is not ready.")
	}
	return
}

func inFloor(floor int) {
	if floor != 1 {
		panic("That floor is outside this tier.")
	}
}

func turnRefusal(seat string) string {
	if seat == run.SeatB {
		return "Player B moves now."
	}
	return "Player A moves now."
}

func requireUser(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the hall directly.")
	}
	return cur.Previous().Address()
}

func requireDoor(cur realm) {
	if !cur.IsCurrent() {
		panic("The Vault seals a banked run.")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() || prev.PkgPath() != strings.TrimSuffix(packagePath, "hall/v1")+"vault/v1" {
		panic("The Vault seals a banked run.")
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func flag(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
