package tavern_reversi

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strconv"
	"strings"
	"testing"
)

// realmPkgPath is this realm's path; the test bank funds this address so
// payout tests can observe real coin movement.
const realmPkgPath = "gno.land/r/g14355sv6x5fe3q2c60ehpj2afc7et6g2l479lt4/tavern_reversi"

// ---------------------------------------------------------------------------
// Local test helpers (stdlib only, so the suite needs no external packages)
// ---------------------------------------------------------------------------

// testAddr derives a deterministic test address from a short name,
// mirroring gno.land/p/nt/testutils/v0.TestAddress.
func testAddr(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func eq(t *testing.T, want, got any) {
	if want != got {
		t.Errorf("want %v, got %v", want, got)
	}
}

func isTrue(t *testing.T, cond bool) {
	if !cond {
		t.Errorf("want true, got false")
	}
}

func isFalse(t *testing.T, cond bool) {
	if cond {
		t.Errorf("want false, got true")
	}
}

func abortString(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case error:
		return x.Error()
	default:
		return "unknown abort value"
	}
}

// abortsWith asserts f aborts: a panic in a function crossed into via
// cross(cur) (CreateGame, MakeMove, ...).
func abortsWith(t *testing.T, msg string, f func()) {
	r := revive(f)
	if r == nil {
		t.Errorf("func should abort with %q", msg)
		return
	}
	if got := abortString(r); got != msg {
		t.Errorf("want abort %q, got %q", msg, got)
	}
}

// panicsWith asserts f panics locally: a panic in a same-realm function
// (plain query functions such as GameCreator).
func panicsWith(t *testing.T, msg string, f func()) {
	didPanic := true
	var value any
	func() {
		defer func() {
			value = recover()
			if value == nil {
				didPanic = false
			}
		}()
		f()
	}()
	if !didPanic {
		t.Errorf("func should panic with %q", msg)
		return
	}
	if got := abortString(value); got != msg {
		t.Errorf("want panic %q, got %q", msg, got)
	}
}

func resetTestState() {
	games = nil
	players = nil
}

func realmAddr() address {
	return chain.PackageAddress(realmPkgPath)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func noCoins() chain.Coins { return chain.Coins{} }

// startGame creates a free game (creator) and joins it (opponent).
func startGame(cur realm, creator, opponent address) int {
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(noCoins())
	id := CreateGame(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(noCoins())
	JoinGame(cross(cur), id)
	return id
}

// startWagerGame creates and joins a wagered game, both sides staking wager.
func startWagerGame(cur realm, creator, opponent address, wager int64) int {
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{"ugnot", wager}})
	id := CreateGame(cross(cur), wager)
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{"ugnot", wager}})
	JoinGame(cross(cur), id)
	return id
}

func filledBoard(fill int) []int {
	b := make([]int, 64)
	for i := range b {
		b[i] = fill
	}
	return b
}

func TestInitialBoard(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	id := CreateGame(cross(cur), 0)
	g := games[id-1]
	eq(t, 1, id)
	eq(t, StatusOpen, g.Status)
	eq(t, Black, g.Turn)
	eq(t, White, g.Board[cellIndex(3, 3)]) // d4
	eq(t, Black, g.Board[cellIndex(4, 3)]) // e4
	eq(t, Black, g.Board[cellIndex(3, 4)]) // d5
	eq(t, White, g.Board[cellIndex(4, 4)]) // e5
	eq(t, 2, GameDiscCount(id, Black))
	eq(t, 2, GameDiscCount(id, White))
	board := GameBoard(id)
	eq(t, 64, len(board))
	eq(t, byte('2'), board[27])
	eq(t, byte('1'), board[28])
	eq(t, byte('1'), board[35])
	eq(t, byte('2'), board[36])
	eq(t, "d3,c4,f5,e6", LegalMoves(id, Black))
	eq(t, "e3,f4,c5,d6", LegalMoves(id, White))
}

func TestCreateGameFree(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	id := CreateGame(cross(cur), 0)
	g := games[id-1]
	eq(t, alice, g.Creator)
	eq(t, address(""), g.Opponent)
	eq(t, int64(0), g.Wager)
	isTrue(t, PlayerExists(alice))
	eq(t, 1000, PlayerElo(alice))
	eq(t, 1, GameCount())
	eq(t, "1", OpenGames())
	eq(t, "", ActiveGames())
}

func TestCreateGameWagerRequiresExactSend(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	// No coins attached.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "must send exactly the wager in ugnot", func() {
		CreateGame(cross(cur), 1000)
	})
	// Short by 1 ugnot.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 999}})
	abortsWith(t, "must send exactly the wager in ugnot", func() {
		CreateGame(cross(cur), 1000)
	})
	// Right amount plus an extra denom.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}, {"other", 5}})
	abortsWith(t, "must send exactly the wager in ugnot", func() {
		CreateGame(cross(cur), 1000)
	})
	// Exact stake works.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := CreateGame(cross(cur), 1000)
	eq(t, 1, id)
	eq(t, int64(1000), GameWager(id))
	// A free game must not carry coins.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	abortsWith(t, "free game: do not send coins", func() {
		CreateGame(cross(cur), 0)
	})
}

func TestCreateGameNegativeWagerRejected(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "wager cannot be negative", func() {
		CreateGame(cross(cur), -1)
	})
}

func TestJoinGame(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	id := CreateGame(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	JoinGame(cross(cur), id)
	g := games[id-1]
	eq(t, StatusActive, g.Status)
	eq(t, bob, g.Opponent)
	eq(t, Black, g.Turn)
	eq(t, "", OpenGames())
	eq(t, "1", ActiveGames())
	eq(t, "1", GamesOf(alice))
	eq(t, "1", GamesOf(bob))
}

func TestJoinGameWrongStakeRejected(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	id := CreateGame(cross(cur), 5000)
	// Joiner short by 1 ugnot.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 4999}})
	abortsWith(t, "must send exactly the wager in ugnot", func() {
		JoinGame(cross(cur), id)
	})
	// Joiner overpays.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5001}})
	abortsWith(t, "must send exactly the wager in ugnot", func() {
		JoinGame(cross(cur), id)
	})
	// Exact match works.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	JoinGame(cross(cur), id)
	eq(t, StatusActive, games[id-1].Status)
	// Joining a free game with coins attached is rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	id2 := CreateGame(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100}})
	abortsWith(t, "free game: do not send coins", func() {
		JoinGame(cross(cur), id2)
	})
}

func TestJoinOwnGameRejected(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	id := CreateGame(cross(cur), 0)
	abortsWith(t, "creator cannot join their own game", func() {
		JoinGame(cross(cur), id)
	})
}

func TestJoinFinishedGameRejected(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	carol := testAddr("carol")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "game is not open", func() {
		JoinGame(cross(cur), id)
	})
}

func TestMakeMoveLegalFlip(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 3, 2) // d3 flips d4
	eq(t, 1, flipped)
	g := games[id-1]
	eq(t, Black, g.Board[cellIndex(3, 2)])
	eq(t, Black, g.Board[cellIndex(3, 3)]) // d4 flipped
	eq(t, White, g.Turn)                   // turn passes to White
	eq(t, 1, g.Moves)
	eq(t, "d3", g.LastMove)
	eq(t, 4, GameDiscCount(id, Black))
	eq(t, 1, GameDiscCount(id, White))
}

func TestMakeMoveIllegalNoFlip(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	// a1 flips nothing.
	abortsWith(t, "illegal move: must flip at least one disc", func() {
		MakeMove(cross(cur), id, 0, 0)
	})
	// Off the board.
	abortsWith(t, "move is off the board", func() {
		MakeMove(cross(cur), id, 8, 0)
	})
	abortsWith(t, "move is off the board", func() {
		MakeMove(cross(cur), id, 0, -1)
	})
}

func TestMakeMoveOccupied(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	// d4 is occupied by White from the start.
	abortsWith(t, "illegal move: must flip at least one disc", func() {
		MakeMove(cross(cur), id, 3, 3)
	})
}

func TestMakeMoveOutOfTurn(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// White (bob) tries to move first; Black moves first.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "not your turn", func() {
		MakeMove(cross(cur), id, 2, 4)
	})
}

func TestMakeMoveThirdPlayer(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	carol := testAddr("carol")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "only the two players can move in this game", func() {
		MakeMove(cross(cur), id, 3, 2)
	})
}

func TestFlipMultipleDirections(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// Black anchors at N/S/E/W of the centre, White in between.
	b := filledBoard(Empty)
	b[cellIndex(3, 1)] = Black
	b[cellIndex(3, 5)] = Black
	b[cellIndex(1, 3)] = Black
	b[cellIndex(5, 3)] = Black
	b[cellIndex(3, 2)] = White
	b[cellIndex(3, 4)] = White
	b[cellIndex(2, 3)] = White
	b[cellIndex(4, 3)] = White
	games[id-1].Board = b
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 3, 3)
	eq(t, 4, flipped)
	g := games[id-1]
	eq(t, Black, g.Board[cellIndex(3, 2)])
	eq(t, Black, g.Board[cellIndex(3, 4)])
	eq(t, Black, g.Board[cellIndex(2, 3)])
	eq(t, Black, g.Board[cellIndex(4, 3)])
	eq(t, 0, GameDiscCount(id, White))
}

func TestFlipAllEightDirections(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// Black ring two away from the centre, White ring one away.
	b := filledBoard(Empty)
	for _, c := range [][2]int{{1, 1}, {3, 1}, {5, 1}, {1, 3}, {5, 3}, {1, 5}, {3, 5}, {5, 5}} {
		b[cellIndex(c[0], c[1])] = Black
	}
	for _, c := range [][2]int{{2, 2}, {3, 2}, {4, 2}, {2, 3}, {4, 3}, {2, 4}, {3, 4}, {4, 4}} {
		b[cellIndex(c[0], c[1])] = White
	}
	games[id-1].Board = b
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 3, 3)
	eq(t, 8, flipped)
	g := games[id-1]
	for _, c := range [][2]int{{2, 2}, {3, 2}, {4, 2}, {2, 3}, {4, 3}, {2, 4}, {3, 4}, {4, 4}} {
		eq(t, Black, g.Board[cellIndex(c[0], c[1])])
	}
	eq(t, 0, GameDiscCount(id, White))
	eq(t, 17, GameDiscCount(id, Black))
}

func TestCornerCapture(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	b := filledBoard(Empty)
	b[cellIndex(1, 0)] = White
	b[cellIndex(2, 0)] = Black
	b[cellIndex(6, 7)] = Black
	b[cellIndex(5, 7)] = White
	games[id-1].Board = b
	// Black takes the a1 corner, flipping b1.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 0, 0)
	eq(t, 1, flipped)
	eq(t, Black, games[id-1].Board[cellIndex(0, 0)])
	eq(t, Black, games[id-1].Board[cellIndex(1, 0)])
	// White takes the h8 corner, flipping g8.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	flipped = MakeMove(cross(cur), id, 7, 7)
	eq(t, 1, flipped)
	eq(t, White, games[id-1].Board[cellIndex(7, 7)])
	eq(t, White, games[id-1].Board[cellIndex(6, 7)])
}

func TestPassWhenNoMoves(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// All Black except one White at a1; only a2 and h8 are empty.
	// Black has no legal move; White's only move is h8 (diagonal to a1).
	b := filledBoard(Black)
	b[cellIndex(0, 0)] = White
	b[cellIndex(0, 1)] = Empty
	b[cellIndex(7, 7)] = Empty
	games[id-1].Board = b
	games[id-1].Turn = Black
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	Pass(cross(cur), id)
	g := games[id-1]
	eq(t, StatusActive, g.Status)
	eq(t, White, g.Turn)
	eq(t, 1, g.PassCount)
	eq(t, alice, g.LastPass)
	// White plays h8, flipping the whole a1 diagonal (6 discs).
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 7, 7)
	eq(t, 6, flipped)
	eq(t, White, games[id-1].Board[cellIndex(7, 7)])
	eq(t, 0, games[id-1].PassCount) // a move resets the pass count
}

func TestIllegalPassRejected(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "you have legal moves; pass is not allowed", func() {
		Pass(cross(cur), id)
	})
	// A third player cannot pass either.
	carol := testAddr("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "only the two players can pass in this game", func() {
		Pass(cross(cur), id)
	})
}

func TestAutoPassAfterMove(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// All White except a Black frame that leaves White no move at h1
	// after Black plays a1. Empty squares: a1 and h1.
	b := filledBoard(White)
	for _, c := range [][2]int{
		{1, 0}, {0, 1}, {2, 2}, {5, 0},
		{7, 1}, {7, 2}, {7, 3}, {7, 4}, {7, 5}, {7, 6}, {7, 7},
		{6, 1}, {5, 2}, {4, 3}, {3, 4}, {2, 5}, {1, 6}, {0, 7},
	} {
		b[cellIndex(c[0], c[1])] = Black
	}
	b[cellIndex(0, 0)] = Empty
	b[cellIndex(7, 0)] = Empty
	games[id-1].Board = b
	games[id-1].Turn = Black
	// Black plays a1, flipping b2. White has no move at h1, so White
	// passes automatically and it is Black's turn again.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 0, 0)
	eq(t, 1, flipped)
	g := games[id-1]
	eq(t, StatusActive, g.Status)
	eq(t, Black, g.Turn)
	eq(t, 1, g.PassCount)
	eq(t, bob, g.LastPass)
	// Black plays h1, flipping g1; the board is full and White wins on discs.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped = MakeMove(cross(cur), id, 7, 0)
	eq(t, 1, flipped)
	eq(t, StatusFinished, g.Status)
	eq(t, bob, g.Winner)
	isFalse(t, g.IsDraw)
}

func TestFullBoardEndgame(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	b := filledBoard(Black)
	b[cellIndex(0, 1)] = White
	b[cellIndex(7, 7)] = White
	b[cellIndex(0, 0)] = Empty
	games[id-1].Board = b
	games[id-1].Turn = Black
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 0, 0)
	eq(t, 1, flipped)
	g := games[id-1]
	eq(t, StatusFinished, g.Status)
	eq(t, alice, g.Winner)
	isFalse(t, g.IsDraw)
	eq(t, 63, GameDiscCount(id, Black))
	eq(t, 1, GameDiscCount(id, White))
	eq(t, 1016, PlayerElo(alice))
	eq(t, 984, PlayerElo(bob))
}

func TestDrawEndgame(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// 30 Black / 33 White with a1 empty; Black plays a1, flips b1,
	// and the board ends 32-32.
	b := filledBoard(Black)
	b[cellIndex(0, 0)] = Empty
	b[cellIndex(0, 1)] = White
	for y := 3; y <= 6; y++ {
		for x := 0; x < 8; x++ {
			b[cellIndex(x, y)] = White
		}
	}
	games[id-1].Board = b
	games[id-1].Turn = Black
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	flipped := MakeMove(cross(cur), id, 0, 0)
	eq(t, 1, flipped)
	g := games[id-1]
	eq(t, StatusFinished, g.Status)
	isTrue(t, g.IsDraw)
	eq(t, address(""), g.Winner)
	eq(t, 32, GameDiscCount(id, Black))
	eq(t, 32, GameDiscCount(id, White))
	// A draw at equal ratings changes nobody's Elo.
	eq(t, 1000, PlayerElo(alice))
	eq(t, 1000, PlayerElo(bob))
	eq(t, 1, PlayerDraws(alice))
	eq(t, 1, PlayerDraws(bob))
	eq(t, 0, PlayerWins(alice))
}

func TestResign(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id)
	g := games[id-1]
	eq(t, StatusFinished, g.Status)
	eq(t, bob, g.Winner)
	isFalse(t, g.IsDraw)
	// Equal ratings: winner +16, loser -16.
	eq(t, 984, PlayerElo(alice))
	eq(t, 1016, PlayerElo(bob))
	eq(t, 1, PlayerWins(bob))
	eq(t, 1, PlayerLosses(alice))
	eq(t, 1, PlayerGames(alice))
	// No further moves after the game ends.
	abortsWith(t, "game is not active", func() {
		MakeMove(cross(cur), id, 3, 2)
	})
}

func TestEloWinLoss(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	// White resigns: Black wins.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id)
	eq(t, 1016, PlayerElo(alice))
	eq(t, 984, PlayerElo(bob))
	eq(t, 1, PlayerWins(alice))
	eq(t, 1, PlayerLosses(bob))
	// A third player cannot resign a game they are not in.
	carol := testAddr("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "game is not active", func() {
		Resign(cross(cur), id)
	})
}

func TestWagerWinPayout(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", 100000000}})
	id := startWagerGame(cur, alice, bob, 1000)
	// Black resigns: White takes the whole 2000 ugnot pot.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id)
	eq(t, int64(2000), balanceOf(bob))
	eq(t, int64(0), balanceOf(alice))
	eq(t, int64(100000000-2000), balanceOf(realmAddr()))
}

func TestWagerDrawSplit(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", 100000000}})
	id := startWagerGame(cur, alice, bob, 1000)
	// Force the 32-32 draw endgame from TestDrawEndgame.
	b := filledBoard(Black)
	b[cellIndex(0, 0)] = Empty
	b[cellIndex(0, 1)] = White
	for y := 3; y <= 6; y++ {
		for x := 0; x < 8; x++ {
			b[cellIndex(x, y)] = White
		}
	}
	games[id-1].Board = b
	games[id-1].Turn = Black
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	MakeMove(cross(cur), id, 0, 0)
	isTrue(t, games[id-1].IsDraw)
	eq(t, int64(1000), balanceOf(alice))
	eq(t, int64(1000), balanceOf(bob))
	eq(t, int64(100000000-2000), balanceOf(realmAddr()))
}

func TestSplitPotOddRemainder(cur realm, t *testing.T) {
	// The pot is always even with matched stakes, but the split rule is
	// defined for odd pots too: the 1 ugnot remainder goes to the creator.
	creatorShare, opponentShare := splitPot(2001)
	eq(t, int64(1001), creatorShare)
	eq(t, int64(1000), opponentShare)
	creatorShare, opponentShare = splitPot(2000)
	eq(t, int64(1000), creatorShare)
	eq(t, int64(1000), opponentShare)
	creatorShare, opponentShare = splitPot(1)
	eq(t, int64(1), creatorShare)
	eq(t, int64(0), opponentShare)
}

func TestCancelGameRefund(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", 100000000}})
	// Only the creator can cancel.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	id := CreateGame(cross(cur), 5000)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "only the creator can cancel this game", func() {
		CancelGame(cross(cur), id)
	})
	// Creator cancels: full refund of the stake.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	CancelGame(cross(cur), id)
	eq(t, StatusCancelled, games[id-1].Status)
	eq(t, int64(5000), balanceOf(alice))
	eq(t, int64(100000000-5000), balanceOf(realmAddr()))
	// An active game cannot be cancelled.
	id2 := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	abortsWith(t, "only an open game can be cancelled", func() {
		CancelGame(cross(cur), id2)
	})
}

func TestLeaderboardOrdering(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	carol := testAddr("carol")
	dave := testAddr("dave")
	// Alice beats Bob.
	id1 := startGame(cur, alice, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id1)
	// Carol beats Dave.
	id2 := startGame(cur, carol, dave)
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id2)
	// Carol beats Alice: Carol 1032, Alice 1000, Bob/Dave 984.
	id3 := startGame(cur, carol, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(noCoins())
	Resign(cross(cur), id3)
	eq(t, 4, PlayerCount())
	eq(t, 1032, PlayerElo(carol))
	eq(t, 1000, PlayerElo(alice))
	top2 := string(carol) + ":1032:2-0-0;" + string(alice) + ":1000:1-1-0"
	eq(t, top2, Leaderboard(2))
	full := Leaderboard(0)
	isTrue(t, strings.Contains(full, string(bob)+":984:0-1-0"))
	isTrue(t, strings.Contains(full, string(dave)+":984:0-1-0"))
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	alice := testAddr("alice")
	bob := testAddr("bob")
	id := startGame(cur, alice, bob)
	home := Render("")
	isTrue(t, strings.Contains(home, "Tavern Reversi"))
	isTrue(t, strings.Contains(home, "Leaderboard"))
	isTrue(t, strings.Contains(home, "Open challenges"))
	isTrue(t, strings.Contains(home, "How to play"))
	game := Render(strconv.Itoa(id))
	isTrue(t, strings.Contains(game, "Game 1"))
	isTrue(t, strings.Contains(game, "⚫"))
	isTrue(t, strings.Contains(game, "⚪"))
	isTrue(t, strings.Contains(game, "| a | b | c | d | e | f | g | h |"))
	isTrue(t, strings.Contains(home, "tavern_reversi:1"))
	// A bogus path falls back to the overview; the path is never echoed.
	eq(t, home, Render("../../../etc/passwd"))
	eq(t, home, Render("99"))
}

func TestInvalidGameID(cur realm, t *testing.T) {
	defer resetTestState()
	panicsWith(t, "game not found", func() {
		GameCreator(99)
	})
	panicsWith(t, "game not found", func() {
		GameCreator(0)
	})
}
