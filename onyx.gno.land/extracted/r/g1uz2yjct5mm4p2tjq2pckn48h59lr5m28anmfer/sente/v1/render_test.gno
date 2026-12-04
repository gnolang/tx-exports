package sente

import (
	"strings"
	"testing"
)

func mustContain(t *testing.T, page, path string, wants ...string) {
	t.Helper()
	for _, w := range wants {
		if !strings.Contains(page, w) {
			t.Fatalf("Render(%q) lacks %q", path, w)
		}
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	id := newGame(cur, 24)
	moves(cur, id, "E5", "C3")
	ids := itoa(id)
	testing.SetRealm(testing.NewUserRealm(alice))
	open := OpenChallenge(cross(cur), 13, 13, "white", 48)

	mustContain(t, Render(""), "", "# Sente", "## Daily puzzle", "data:image/svg+xml;base64,", "<gno-columns>",
		"$help&func=AcceptChallenge&id="+itoa(open), "## Live games", "## Ladder")
	game := Render("game/" + ids)
	mustContain(t, game, "game/"+ids, "# Game "+ids, `<gno-form exec="Play">`, `value="`+ids+`"`,
		"$help&func=Play&id="+ids+"&vertex=pass", "$help&func=Resign&id="+ids, "black to move",
		"1.B E5 · 2.W C3", "| 9 |", "$help&func=Play&id="+ids+"&vertex=A9")
	if strings.Contains(game, "vertex=E5)") {
		t.Fatal("an occupied point must not be a move link")
	}
	mustContain(t, Render("game/"+ids+"/sgf"), "sgf", "(;GM[1]FF[4]", ";B[ee];W[cg])")
	mustContain(t, Render("game/"+itoa(open)), "open", "(open seat)", "$help&func=AcceptChallenge&id="+itoa(open))
	mustContain(t, Render("challenges"), "challenges", `<gno-form exec="OpenChallenge">`, `name="komiHalves"`)
	mustContain(t, Render("ladder"), "ladder", "| # | Player | Rating |")
	mustContain(t, Render("player/"+alice.String()), "player", "Rating **", "[Game "+ids+"]")
	mustContain(t, Render("puzzles"), "puzzles", "[Ladder]", "[Snapback]", "[Net]", "| Solved by |")
	mustContain(t, Render("puzzle/3"), "puzzle/3", "# Puzzle 3: Ladder", `<gno-form exec="SolvePuzzle">`, "data:image/svg+xml")
	mustContain(t, Render("puzzle/1/"+alice.String()), "attempt", "No attempt yet by")
	mustContain(t, Render("about"), "about", "simple ko", "area scoring")
	mustContain(t, Render("nope"), "nope", "# Not found")
	mustContain(t, Render("game/999"), "missing", "# No game 999")
}

// The address part of a puzzle page path is shown only after it parses as an
// address, so a crafted link cannot put its own markdown or HTML on the page.
func TestPuzzlePageDoesNotEchoThePath(t *testing.T) {
	for _, who := range []string{"[x](:about)", "<b>hi<b>", "g1[click](https://example.com)aaaaaaaaaaaaaaaaaaaaaa"} {
		p := Render("puzzle/1/" + who)
		if strings.Contains(p, who) || strings.Contains(p, "[click]") || strings.Contains(p, "[x]") || strings.Contains(p, "<b>") {
			t.Fatalf("puzzle page echoes %q", who)
		}
		mustContain(t, p, who, "That is not an address.")
	}
}

// A cancelled challenge never had a second player: no empty player links and
// no empty PB[]/PW[] in its record.
func TestCancelledChallengePage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenChallenge(cross(cur), 9, 13, "black", 24)
	CancelChallenge(cross(cur), id)
	p := Render("game/" + itoa(id))
	if strings.Contains(p, "[](") {
		t.Fatal("empty player link on a cancelled challenge")
	}
	mustContain(t, p, "cancelled", "**Black** "+playerLink(alice), "**White** (nobody)")
	sgf := Render("game/" + itoa(id) + "/sgf")
	if strings.Contains(sgf, "PB[") || strings.Contains(sgf, "PW[") {
		t.Fatal("empty player names in the SGF")
	}
	mustContain(t, sgf, "sgf", "RU[Chinese]")
}
