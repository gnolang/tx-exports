// Package tengen implements on-chain correspondence and block-clock Go (weiqi/baduk)
// matches, dead-stone agreement, timeout claims, Elo ratings, and a full gnoweb UI.
package tengen

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	realmPkgPath = "gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	gRealmPath   = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	gDailyPath   = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/daily"
	gCupPath     = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/cup"
)

var (
	RealmLink = txlink.Realm(realmPkgPath)

	nextGameID seqid.ID
	games      *avl.Tree // seqid.ID.String() -> *Game
	players    *avl.Tree // address.String() -> *Player
	router     *mux.Router
)

func init() {
	games = avl.NewTree()
	players = avl.NewTree()
	initRouter()
	buildLobbyAnimation()
}

// CreateChallenge opens a new block-timed Go match challenge, either open to
// any opponent or directed to a specific Gno address.
func CreateChallenge(cur realm, size int, komiTenths int, colorPref string, opponent string, timeoutBlocks int64) uint64 {
	caller := cur.Previous().Address()
	if timeoutBlocks <= 0 {
		timeoutBlocks = DefaultTimeoutBlocks
	}
	return createChallengeInternal(caller, size, komiTenths, colorPref, opponent, TimeModeBlocks, timeoutBlocks, 0)
}

// CreateCorrespondenceChallenge opens a correspondence Go match challenge where
// each move has a wall-clock deadline of daysPerMove days (1..30, default 3).
func CreateCorrespondenceChallenge(cur realm, size int, komiTenths int, colorPref string, opponent string, daysPerMove int64) uint64 {
	caller := cur.Previous().Address()
	if daysPerMove <= 0 {
		daysPerMove = DefaultDaysPerMove
	}
	if daysPerMove > 30 {
		panic("tengen: daysPerMove must be between 1 and 30")
	}
	return createChallengeInternal(caller, size, komiTenths, colorPref, opponent, TimeModeDays, 0, daysPerMove*SecondsPerDay)
}

func createChallengeInternal(caller address, size int, komiTenths int, colorPref string, opponent string, timeMode string, timeoutBlocks int64, timeoutSeconds int64) uint64 {
	if !goban.IsSupportedSize(size) {
		panic("tengen: board size must be 9, 13, or 19")
	}
	if komiTenths < -500 || komiTenths > 500 {
		panic("tengen: komiTenths must be between -500 and 500")
	}

	pref := strings.ToLower(strings.TrimSpace(colorPref))
	if pref == "" {
		pref = "auto"
	}
	if pref != "black" && pref != "white" && pref != "auto" {
		panic("tengen: colorPref must be black, white, or auto")
	}

	var oppAddr address
	cleanOpp := strings.TrimSpace(opponent)
	if cleanOpp != "" {
		oppAddr = address(cleanOpp)
		if !oppAddr.IsValid() {
			panic("tengen: invalid opponent address")
		}
		if oppAddr == caller {
			panic("tengen: cannot challenge yourself")
		}
	}

	b, err := goban.NewBoard(size)
	if err != nil {
		panic(err.Error())
	}

	id := nextGameID.Next()
	nowH := runtime.ChainHeight()
	nowT := time.Now()

	g := &Game{
		ID:             id,
		Creator:        caller,
		Opponent:       oppAddr,
		ColorPref:      pref,
		Size:           size,
		KomiTenths:     komiTenths,
		TimeMode:       timeMode,
		TimeoutBlocks:  timeoutBlocks,
		TimeoutSeconds: timeoutSeconds,
		Board:          b,
		Status:         StatusOpen,
		CreatedBlock:   nowH,
		LastMoveBlock:  nowH,
		CreatedAt:      nowT,
		LastMoveAt:     nowT,
	}
	games.Set(id.String(), g)
	ensurePlayer(caller)

	chain.Emit(
		"ChallengeCreated",
		"gameID", strconv.FormatUint(uint64(id), 10),
		"creator", caller.String(),
		"size", strconv.Itoa(size),
		"opponent", oppAddr.String(),
		"timeMode", timeMode,
	)
	return uint64(id)
}

// CancelChallenge cancels an open challenge before an opponent accepts it.
func CancelChallenge(cur realm, gameID uint64) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusOpen {
		panic("tengen: only open challenges can be cancelled")
	}
	if g.Creator != caller {
		panic("tengen: only the creator can cancel a challenge")
	}
	g.Status = StatusFinished
	g.Result = "Cancelled"

	chain.Emit(
		"ChallengeCancelled",
		"gameID", strconv.FormatUint(gameID, 10),
		"creator", caller.String(),
	)
}

// AcceptChallenge joins an open or direct challenge and starts the game.
func AcceptChallenge(cur realm, gameID uint64) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusOpen {
		panic("tengen: challenge is not open")
	}
	if g.Creator == caller {
		panic("tengen: cannot accept your own challenge")
	}
	if g.Opponent != "" && g.Opponent != caller {
		panic("tengen: direct challenge is reserved for another address")
	}

	nowH := runtime.ChainHeight()
	nowT := time.Now()

	switch g.ColorPref {
	case "black":
		g.Black = g.Creator
		g.White = caller
	case "white":
		g.Black = caller
		g.White = g.Creator
	default:
		// Deterministic color assignment from gameID and acceptance block height.
		if (uint64(g.ID)+uint64(nowH))%2 == 0 {
			g.Black = g.Creator
			g.White = caller
		} else {
			g.Black = caller
			g.White = g.Creator
		}
	}

	g.Status = StatusActive
	g.LastMoveBlock = nowH
	g.LastMoveAt = nowT

	pBlack := ensurePlayer(g.Black)
	pWhite := ensurePlayer(g.White)
	pBlack.GameIDs = append(pBlack.GameIDs, uint64(g.ID))
	pWhite.GameIDs = append(pWhite.GameIDs, uint64(g.ID))

	chain.Emit(
		"ChallengeAccepted",
		"gameID", strconv.FormatUint(gameID, 10),
		"black", g.Black.String(),
		"white", g.White.String(),
	)
}

// PlayMove executes a stone placement (e.g. "D4") or "PASS" for the active player.
func PlayMove(cur realm, gameID uint64, coord string) {
	playMove(cur.Previous().Address(), gameID, coord, "")
}

// PlayMoveWithNote plays a move and records the player's one-line note about it
// (at most MaxNoteRunes characters), shown next to the move on the game page.
// AI agents use it to explain each move; people can use it as a game diary.
func PlayMoveWithNote(cur realm, gameID uint64, coord string, note string) {
	playMove(cur.Previous().Address(), gameID, coord, cleanNote(note))
}

// MaxNoteRunes is the longest move note the realm accepts.
const MaxNoteRunes = 160

func cleanNote(note string) string {
	note = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(note, "\r", " "), "\n", " "))
	if len([]rune(note)) > MaxNoteRunes {
		panic("tengen: a move note can be at most " + strconv.Itoa(MaxNoteRunes) + " characters")
	}
	return note
}

func playMove(caller address, gameID uint64, coord string, note string) {
	g := mustGetGame(gameID)
	if g.Status != StatusActive {
		panic("tengen: game is not active")
	}

	expected := g.Black
	if g.Board.Turn == goban.White {
		expected = g.White
	}
	if caller != expected {
		panic("tengen: not your turn")
	}

	captured, err := g.Board.PlayCoord(coord)
	if err != nil {
		panic(err.Error())
	}
	if note != "" || len(g.Notes) > 0 {
		for len(g.Notes) < g.Board.MoveCount()-1 {
			g.Notes = append(g.Notes, "")
		}
		g.Notes = append(g.Notes, note)
	}

	g.LastMoveBlock = runtime.ChainHeight()
	g.LastMoveAt = time.Now()

	limitReached := g.Board.MoveCount() >= maxMoves(g)
	if g.Board.IsOver() || limitReached {
		g.Status = StatusScoring
		g.DeadStones = nil
		g.DeadAgreedBlack = false
		g.DeadAgreedWhite = false
		g.DeadRevision++
		if limitReached && !g.Board.IsOver() {
			chain.Emit(
				"MoveLimitReached",
				"gameID", strconv.FormatUint(gameID, 10),
				"moves", strconv.Itoa(g.Board.MoveCount()),
			)
		}
	}

	chain.Emit(
		"MovePlayed",
		"gameID", strconv.FormatUint(gameID, 10),
		"player", caller.String(),
		"coord", strings.ToUpper(strings.TrimSpace(coord)),
		"captures", strconv.Itoa(len(captured)),
	)
}

// Pass passes the current player's turn. Two consecutive passes enter scoring.
func Pass(cur realm, gameID uint64) {
	playMove(cur.Previous().Address(), gameID, "PASS", "")
}

// SetName gives the caller's address a display name (2-32 letters, digits,
// spaces and . _ - ( ) ' characters) shown instead of the address on every page.
// An empty name removes it.
func SetName(cur realm, name string) {
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	if name != "" {
		if len(name) < 2 || len(name) > 32 {
			panic("tengen: a name must be 2 to 32 characters")
		}
		for _, r := range name {
			ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
				r == ' ' || r == '.' || r == '_' || r == '-' || r == '(' || r == ')' || r == '\''
			if !ok {
				panic("tengen: a name may use letters, digits, spaces and . _ - ( ) '")
			}
		}
	}
	p := ensurePlayer(caller)
	p.Name = name
	chain.Emit("NameSet", "player", caller.String(), "name", name)
}

// Resign concedes an active or scoring game to the opponent.
func Resign(cur realm, gameID uint64) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusActive && g.Status != StatusScoring {
		panic("tengen: game is not in progress")
	}
	if caller != g.Black && caller != g.White {
		panic("tengen: caller is not a player in this game")
	}

	if caller == g.Black {
		finishGame(g, g.White, "W+R", 0.0)
	} else {
		finishGame(g, g.Black, "B+R", 1.0)
	}
}

// MarkDeadGroup toggles all stones in the connected group at coord as dead or alive
// during the post-pass dead-stone agreement phase.
func MarkDeadGroup(cur realm, gameID uint64, coord string) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusScoring {
		panic("tengen: game is not in scoring phase")
	}
	if caller != g.Black && caller != g.White {
		panic("tengen: only players can mark dead stones")
	}

	pt, err := goban.ParseCoord(coord, g.Size)
	if err != nil {
		panic(err.Error())
	}
	if g.Board.At(pt.X, pt.Y) == goban.Empty {
		panic("tengen: intersection is empty")
	}

	grp, _ := g.Board.GroupAndLiberties(pt.X, pt.Y)
	// Check if pt is currently marked dead.
	currentlyDead := false
	for _, dp := range g.DeadStones {
		if dp.X == pt.X && dp.Y == pt.Y {
			currentlyDead = true
			break
		}
	}

	inGrp := func(p goban.Point) bool {
		for _, gp := range grp {
			if gp.X == p.X && gp.Y == p.Y {
				return true
			}
		}
		return false
	}

	var updated []goban.Point
	for _, dp := range g.DeadStones {
		if !inGrp(dp) {
			updated = append(updated, dp)
		}
	}
	if !currentlyDead {
		updated = append(updated, grp...)
	}

	g.DeadStones = updated
	g.DeadAgreedBlack = false
	g.DeadAgreedWhite = false
	g.DeadRevision++
	// The scoring clock keeps running from the second pass: toggling groups must not
	// let a player postpone the end of the game forever.

	chain.Emit(
		"DeadGroupToggled",
		"gameID", strconv.FormatUint(gameID, 10),
		"player", caller.String(),
		"coord", goban.FormatCoord(pt, g.Size),
		"revision", strconv.FormatUint(g.DeadRevision, 10),
	)
}

// ConfirmDeadStones records a player's agreement on the dead-stone selection with
// the given revision (GetGame(...).DeadRevision). If the selection changed since the
// caller looked at it, the call panics and the caller must review and confirm again.
// Once both players agree, Chinese area scoring runs on-chain and finalizes the game.
func ConfirmDeadStones(cur realm, gameID uint64, revision uint64) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusScoring {
		panic("tengen: game is not in scoring phase")
	}
	if revision != g.DeadRevision {
		panic("tengen: the dead-stone selection changed (now revision " +
			strconv.FormatUint(g.DeadRevision, 10) + "); review it and confirm again")
	}
	if caller == g.Black {
		g.DeadAgreedBlack = true
	} else if caller == g.White {
		g.DeadAgreedWhite = true
	} else {
		panic("tengen: caller is not a player in this game")
	}

	if g.DeadAgreedBlack && g.DeadAgreedWhite {
		scoreAndFinish(g)
	}
}

// DisputeDeadStones rejects the current dead-stone proposal and resumes play.
func DisputeDeadStones(cur realm, gameID uint64) {
	caller := cur.Previous().Address()
	g := mustGetGame(gameID)
	if g.Status != StatusScoring {
		panic("tengen: game is not in scoring phase")
	}
	if caller != g.Black && caller != g.White {
		panic("tengen: only players can dispute dead stones")
	}

	g.Board.PassCount = 0
	g.DeadStones = nil
	g.DeadAgreedBlack = false
	g.DeadAgreedWhite = false
	g.DeadRevision++
	g.Status = StatusActive
	g.LastMoveBlock = runtime.ChainHeight()
	g.LastMoveAt = time.Now()

	chain.Emit(
		"DeadStonesDisputed",
		"gameID", strconv.FormatUint(gameID, 10),
		"player", caller.String(),
	)
}

// ClaimTimeout ends a stalled active or scoring game after its block or
// correspondence-day clock has expired.
func ClaimTimeout(cur realm, gameID uint64) {
	_ = cur
	g := mustGetGame(gameID)
	if g.Status != StatusActive && g.Status != StatusScoring {
		panic("tengen: game is not active or scoring")
	}
	if g.TimeMode == TimeModeDays {
		elapsedSec := time.Now().Unix() - g.LastMoveAt.Unix()
		if elapsedSec <= g.TimeoutSeconds {
			panic("tengen: correspondence timeout has not expired yet")
		}
	} else {
		elapsed := runtime.ChainHeight() - g.LastMoveBlock
		if elapsed <= g.TimeoutBlocks {
			panic("tengen: timeout has not expired yet")
		}
	}

	if g.Status == StatusActive {
		// A player who never made a single move loses on time, but the game is not
		// rated: an abandoned challenge should not move anyone's rating.
		neverMoved := g.Board.MoveCount() < 2
		if g.Board.Turn == goban.Black {
			finishGameRated(g, g.White, "W+Time", 0.0, !neverMoved)
		} else {
			finishGameRated(g, g.Black, "B+Time", 1.0, !neverMoved)
		}
		return
	}

	// Scoring phase stall handling. The clock started at the second pass.
	// One player confirmed the current dead-stone marking and the other never
	// answered: the silent player loses on time.
	if g.DeadAgreedBlack && !g.DeadAgreedWhite {
		finishGame(g, g.Black, "B+Time", 1.0)
		return
	}
	if g.DeadAgreedWhite && !g.DeadAgreedBlack {
		finishGame(g, g.White, "W+Time", 0.0)
		return
	}
	// Nobody confirmed the current marking: no stone is treated as dead and the
	// board is scored exactly as it stands.
	g.DeadStones = nil
	scoreAndFinish(g)
}

// scoreAndFinish runs Chinese area scoring on the current board with the agreed
// dead stones and finalizes the game.
func scoreAndFinish(g *Game) {
	res, err := goban.ScoreChinese(g.Board, g.DeadStones, g.KomiTenths)
	if err != nil {
		panic(err.Error())
	}
	g.Score = res
	var winner address
	outcome := 0.5
	if res.Winner == goban.Black {
		winner = g.Black
		outcome = 1.0
	} else if res.Winner == goban.White {
		winner = g.White
		outcome = 0.0
	}
	finishGame(g, winner, res.Summary(), outcome)
}

func finishGame(g *Game, winner address, result string, outcome float64) {
	finishGameRated(g, winner, result, outcome, true)
}

// movesPerPoint is MaxMovesPerPoint; tests lower it to reach the cap quickly.
var movesPerPoint = MaxMovesPerPoint

func maxMoves(g *Game) int {
	return g.Size * g.Size * movesPerPoint
}

func finishGameRated(g *Game, winner address, result string, outcome float64, rated bool) {
	g.Status = StatusFinished
	g.Winner = winner
	g.Result = result
	g.Rated = rated

	if !rated {
		chain.Emit(
			"GameFinished",
			"gameID", strconv.FormatUint(uint64(g.ID), 10),
			"result", result,
			"winner", winner.String(),
			"rated", "false",
		)
		return
	}

	pb := ensurePlayer(g.Black)
	pw := ensurePlayer(g.White)
	newB, newW := computeEloDelta(pb.Rating, pw.Rating, outcome)
	pb.Rating = newB
	pw.Rating = newW

	if outcome == 1.0 {
		pb.Wins++
		pw.Losses++
	} else if outcome == 0.0 {
		pw.Wins++
		pb.Losses++
	} else {
		pb.Draws++
		pw.Draws++
	}

	chain.Emit(
		"GameFinished",
		"gameID", strconv.FormatUint(uint64(g.ID), 10),
		"result", result,
		"winner", winner.String(),
	)
}

func ensurePlayer(addr address) *Player {
	key := addr.String()
	if val := players.Get(key); val != nil {
		return val.(*Player)
	}
	p := &Player{
		Addr:   addr,
		Rating: DefaultRating,
	}
	players.Set(key, p)
	return p
}

func getGame(gameID uint64) (*Game, bool) {
	if gameID == 0 {
		return nil, false
	}
	key := seqid.ID(gameID).String()
	val := games.Get(key)
	if val == nil {
		return nil, false
	}
	return val.(*Game), true
}

func mustGetGame(gameID uint64) *Game {
	g, ok := getGame(gameID)
	if !ok {
		panic("tengen: game not found")
	}
	return g
}

// GameCount returns the total number of created games.
func GameCount() uint64 {
	return uint64(nextGameID)
}

// GetGame returns a read-only snapshot of game state.
func GetGame(gameID uint64) GameView {
	g := mustGetGame(gameID)
	mode := g.TimeMode
	if mode == "" {
		mode = TimeModeBlocks
	}
	return GameView{
		ID:              uint64(g.ID),
		Creator:         g.Creator,
		Opponent:        g.Opponent,
		Black:           g.Black,
		White:           g.White,
		ColorPref:       g.ColorPref,
		Size:            g.Size,
		KomiTenths:      g.KomiTenths,
		TimeMode:        mode,
		TimeoutBlocks:   g.TimeoutBlocks,
		TimeoutSeconds:  g.TimeoutSeconds,
		LastMoveUnix:    g.LastMoveAt.Unix(),
		Status:          g.Status.String(),
		Turn:            g.Board.Turn.String(),
		MoveCount:       g.Board.MoveCount(),
		BlackCaptures:   g.Board.BlackCaptures,
		WhiteCaptures:   g.Board.WhiteCaptures,
		CreatedBlock:    g.CreatedBlock,
		LastMoveBlock:   g.LastMoveBlock,
		DeadAgreedBlack: g.DeadAgreedBlack,
		DeadAgreedWhite: g.DeadAgreedWhite,
		DeadRevision:    g.DeadRevision,
		MaxMoves:        maxMoves(g),
		Rated:           g.Rated,
		Result:          g.Result,
		Winner:          g.Winner,
	}
}

// GetGameSGF exports a game record in standard SGF FF[4] format.
func GetGameSGF(gameID uint64) string {
	g := mustGetGame(gameID)
	meta := goban.SGFMeta{
		Event:      "Tengen on Gno.land #" + strconv.FormatUint(gameID, 10),
		Date:       g.CreatedAt.Format("2006-01-02"),
		BlackName:  g.Black.String(),
		WhiteName:  g.White.String(),
		Result:     g.Result,
		Rules:      "Chinese",
		Size:       g.Size,
		KomiTenths: g.KomiTenths,
	}
	return goban.EncodeSGF(g.Board, meta)
}

// GetGameSVG exports the current board position as an SVG XML string.
func GetGameSVG(gameID uint64) string {
	g := mustGetGame(gameID)
	opts := goban.SVGOptions{
		ShowCoords: true,
		Dead:       g.DeadStones,
	}
	if g.Score != nil {
		opts.Territory = g.Score.TerritoryMap
	}
	return goban.RenderSVG(g.Board, opts)
}

// GetLegalMoves lists every legal move for the side to play in an active game,
// as space-separated coordinates ("PASS" is always legal and is not listed).
// It returns "" when the game is not in play. Bots and AI agents use it to stay legal.
func GetLegalMoves(gameID uint64) string {
	g := mustGetGame(gameID)
	if g.Status != StatusActive {
		return ""
	}
	pts := g.Board.LegalMoves()
	out := make([]string, 0, len(pts))
	for _, p := range pts {
		out = append(out, goban.FormatCoord(p, g.Size))
	}
	return strings.Join(out, " ")
}

// GetBoardText returns the position as text (X black, O white, . empty) with
// column letters and row numbers, for agents that read the board as text.
func GetBoardText(gameID uint64) string {
	return goban.RenderASCII(mustGetGame(gameID).Board)
}

// GetMoveNotes returns one line per noted move: "<move number> <note>".
func GetMoveNotes(gameID uint64) string {
	g := mustGetGame(gameID)
	var sb strings.Builder
	for i, n := range g.Notes {
		if n == "" {
			continue
		}
		sb.WriteString(strconv.Itoa(i + 1))
		sb.WriteByte(' ')
		sb.WriteString(n)
		sb.WriteByte('\n')
	}
	return sb.String()
}

// GetPlayer returns a read-only snapshot of an address's rating and record.
func GetPlayer(addr address) PlayerView {
	if val := players.Get(addr.String()); val != nil {
		p := val.(*Player)
		return PlayerView{
			Addr:        p.Addr,
			Rating:      p.Rating,
			Wins:        p.Wins,
			Losses:      p.Losses,
			Draws:       p.Draws,
			GamesPlayed: len(p.GameIDs),
			Name:        p.Name,
		}
	}
	return PlayerView{
		Addr:   addr,
		Rating: DefaultRating,
	}
}

// Render serves the gnoweb Markdown UI for Tengen.
func Render(path string) string {
	return router.Render(path)
}
