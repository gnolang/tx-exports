package tengen

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func startTestGame(cur realm) (uint64, address, address) {
	resetRealm()
	alice, bob, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	gid := CreateChallenge(cross(cur), 9, 75, "black", "", 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptChallenge(cross(cur), gid)
	return gid, alice, bob
}

func TestMoveNotesSitNextToTheirMoves(cur realm, t *testing.T) {
	gid, alice, bob := startTestGame(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMoveWithNote(cross(cur), gid, "C3", "Take a corner while Black builds the centre")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMoveWithNote(cross(cur), gid, "G7", "  Second corner,\nkeeping sente  ")

	uassert.Equal(t, "2 Take a corner while Black builds the centre\n3 Second corner, keeping sente\n", GetMoveNotes(gid))

	page := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(page, "Why (written by the player, on chain)"))
	uassert.True(t, strings.Contains(page, "| 1 | B "))
	uassert.True(t, strings.Contains(page, "| 2 | W "))
	uassert.True(t, strings.Contains(page, "| **C3** | Take a corner while Black builds the centre |"))
	uassert.True(t, strings.Contains(page, `exec="PlayMoveWithNote"`))

	// A pass may carry a note too, and the next move without a note stays empty.
	testing.SetRealm(testing.NewUserRealm(bob))
	PlayMoveWithNote(cross(cur), gid, "PASS", "Nothing urgent left for me")
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "D4")
	uassert.Equal(t, "2 Take a corner while Black builds the centre\n3 Second corner, keeping sente\n4 Nothing urgent left for me\n", GetMoveNotes(gid))
	uassert.Equal(t, 5, GetGame(gid).MoveCount)
}

func TestMoveNoteLimitsAndTurn(cur realm, t *testing.T) {
	gid, alice, bob := startTestGame(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	long := strings.Repeat("x", MaxNoteRunes+1)
	uassert.AbortsWithMessage(t, cur, "tengen: a move note can be at most 160 characters",
		func() { PlayMoveWithNote(cross(cur), gid, "E5", long) })
	uassert.Equal(t, 0, GetGame(gid).MoveCount)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "tengen: not your turn",
		func() { PlayMoveWithNote(cross(cur), gid, "E5", "out of turn") })
	uassert.Equal(t, "", GetMoveNotes(gid))
}

func TestSetName(cur realm, t *testing.T) {
	gid, alice, _ := startTestGame(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	SetName(cross(cur), "Gemini Flash (AI)")
	uassert.Equal(t, "Gemini Flash (AI)", GetPlayer(alice).Name)
	page := Render("game/" + strconv.FormatUint(gid, 10))
	uassert.True(t, strings.Contains(page, "Gemini Flash"))
	// Escaped once inside the player link, so gnoweb shows "(AI)", not "\(AI\)".
	uassert.True(t, strings.Contains(page, `[Gemini Flash \(AI\)](`))
	uassert.False(t, strings.Contains(page, `\\(`))

	uassert.AbortsWithMessage(t, cur, "tengen: a name must be 2 to 32 characters",
		func() { SetName(cross(cur), "x") })
	uassert.AbortsWithMessage(t, cur, "tengen: a name may use letters, digits, spaces and . _ - ( ) '",
		func() { SetName(cross(cur), "<script>") })
	SetName(cross(cur), "")
	uassert.Equal(t, "", GetPlayer(alice).Name)
}

func TestAgentQueries(cur realm, t *testing.T) {
	gid, alice, _ := startTestGame(cur)
	legal := strings.Fields(GetLegalMoves(gid))
	uassert.Equal(t, 81, len(legal))
	testing.SetRealm(testing.NewUserRealm(alice))
	PlayMove(cross(cur), gid, "E5")
	legal = strings.Fields(GetLegalMoves(gid))
	uassert.Equal(t, 80, len(legal))
	for _, c := range legal {
		uassert.NotEqual(t, "E5", c)
	}
	text := GetBoardText(gid)
	uassert.True(t, strings.Contains(text, "X"))
	uassert.True(t, strings.Contains(text, "A B C D E F G H J"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), gid)
	uassert.Equal(t, "", GetLegalMoves(gid))
}

func TestLobbyAndClassicPages(cur realm, t *testing.T) {
	resetRealm()
	lobbyAnimation = ""
	before := Render("")
	uassert.True(t, strings.Contains(before, "The lobby board has not been drawn yet"))
	uassert.True(t, strings.Contains(before, "DrawLobbyBoard"))

	alice, _, _ := testAddrs()
	testing.SetRealm(testing.NewUserRealm(alice))
	DrawLobbyBoard(cross(cur))
	drawn := lobbyAnimation
	uassert.True(t, len(drawn) > 50000)
	DrawLobbyBoard(cross(cur)) // a second call changes nothing
	uassert.Equal(t, drawn, lobbyAnimation)

	home := Render("")
	uassert.False(t, strings.Contains(home, "has not been drawn yet"))
	uassert.True(t, strings.Contains(home, "Shusaku vs Gennan Inseki, 1846"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, "Play the house bot (9x9)"))
	uassert.True(t, strings.Contains(home, houseBotAddr))

	list := Render("classics")
	uassert.True(t, strings.Contains(list, "111 public-domain games"))
	uassert.True(t, strings.Contains(list, "Jump to move 127"))

	at127 := Render("classic/ear-reddening-1846?move=127")
	uassert.True(t, strings.Contains(at127, "Move 127 of 325"))
	uassert.True(t, strings.Contains(at127, "This is it: move 127, the ear-reddening move"))
	uassert.True(t, strings.Contains(at127, "Black played **K11**"))
	uassert.True(t, strings.Contains(at127, "?move=128)"))

	start := Render("classic/shusaku-001?move=-4")
	uassert.True(t, strings.Contains(start, "Move 0 of "))
	end := Render("classic/shusaku-001")
	uassert.False(t, strings.Contains(end, "Move 0 of "))

	play := Render("classic/ear-reddening-1846/play")
	uassert.True(t, strings.Contains(play, "playing itself"))
	sgf := Render("classic/ear-reddening-1846/sgf")
	uassert.True(t, strings.Contains(sgf, "PW[Inoue Gennan Inseki]"))
	missing := Render("classic/nope")
	uassert.True(t, strings.Contains(missing, "Game Not Found"))

	agents := Render("agents")
	uassert.True(t, strings.Contains(agents, "GetLegalMoves(id)"))
	uassert.True(t, strings.Contains(agents, "PlayMoveWithNote"))
}
