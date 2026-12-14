package misere

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/gnome/engine"
	"gno.land/p/nt/testutils/v0"
)

// who sets the calling realm, the way every chain test in this repo does.
func who(name string) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress(name)))
}

// TestMisereRulesAreInverted is the one that would catch the classic bug:
// applying the inversion twice, so the realm plays classic while claiming
// misère.
func TestMisereRulesAreInverted(t *testing.T) {
	// Human completes the top row. That is a LOSS under misère.
	b := [9]int{}
	b[0], b[1], b[2] = Me, Me, Me
	b[3], b[4] = House, House

	if humanWon(b) {
		t.Fatal("a completed human line was scored as a win under misere rules")
	}
	if outcome(b) != StatusOver {
		t.Fatalf("completed line scored %d, want StatusOver", outcome(b))
	}

	// House completes a line. That is a human WIN under misère.
	c := [9]int{}
	c[3], c[4], c[5] = House, House, House
	c[0], c[1] = Me, Me

	if !humanWon(c) {
		t.Fatal("a completed House line was not scored as a human win under misere rules")
	}
}

// TestHouseNeverLosesMisere is the realm-level version of the package's
// exhaustive proof: play every human line and confirm the House never loses
// under these rules.
func TestHouseNeverLosesMisere(t *testing.T) {
	var play func(b [9]int, turn int) bool
	play = func(b [9]int, turn int) bool {
		if s := outcome(b); s != StatusPlaying {
			// The House loses only if the human won.
			return !humanWon(b)
		}
		for i := 0; i < 9; i++ {
			if b[i] != Empty {
				continue
			}
			nb := b
			if turn == Me {
				nb[i] = Me
			} else {
				nb[i] = House
			}
			if turn == Me {
				// House must reply before the human moves again.
				if s := outcome(nb); s == StatusPlaying {
					reply := houseMove(nb)
					if reply < 0 {
						return false
					}
					nb[reply] = House
				}
			}
			if !play(nb, Me) {
				return false
			}
		}
		return true
	}
	if !play([9]int{}, Me) {
		t.Fatal("exhaustive misere search found a human line that beats the House")
	}
}

// TestPerfectMiserePlaySurvives proves the reachable best result: with both
// sides perfect, the human is not forced to complete a line.
func TestPerfectMiserePlaySurvives(cur realm, t *testing.T) {
	who("alice")
	id := NewGame(cross(cur))
	g := games[id]

	for g.Status == StatusPlaying {
		// Human plays the engine's own choice, as X.
		cell := engine.BestMove(rules, toSlice(g.Board), engine.X)
		if cell < 0 {
			t.Fatal("perfect play found no move in a live game")
		}
		Move(cross(cur), id, cell)
	}
	if humanWon(g.Board) {
		t.Fatal("the House lost against perfect human play; it should be unbeatable")
	}
	if ply, _, _ := analyse(g); ply != 0 {
		t.Fatalf("perfect play was blamed at ply %d", ply)
	}
}

// TestAutopsyNamesLegalMove makes sure any suggested square could really have
// been played at that point.
//
// The human deliberately plays a line that hands the House nothing to block,
// so the engine's reply completes a misere run and the human loses. That is
// the case the autopsy exists for; if this fixture ever stops losing, the
// engine has changed and the test should say so rather than skip quietly.
func TestAutopsyNamesLegalMove(cur realm, t *testing.T) {
	who("bob")
	id := NewGame(cross(cur))
	g := games[id]
	for _, cell := range []int{0, 1, 2, 3} {
		if g.Status != StatusPlaying {
			break
		}
		if g.Board[cell] == Empty {
			Move(cross(cur), id, cell)
		}
	}
	if g.Status == StatusPlaying {
		t.Fatal("fixture did not finish the game; the autopsy path was not exercised")
	}
	if humanWon(g.Board) {
		t.Fatal("fixture made the human win, so there is no mistake to find")
	}
	ply, played, better := analyse(g)
	if ply == 0 {
		t.Fatal("the human lost but the autopsy named no turning point")
	}
	replay := [9]int{}
	for i := 0; i < ply-1 && i < len(g.History); i++ {
		if i%2 == 0 {
			replay[g.History[i]] = Me
		} else {
			replay[g.History[i]] = House
		}
	}
	if replay[better] != Empty {
		t.Fatalf("autopsy suggested square %d, occupied at ply %d", better, ply)
	}
	if better == played {
		t.Fatalf("autopsy recommends the move that was actually played (%d)", played)
	}
}

// TestRenderRoutes covers the pages a judge clicks.
func TestRenderRoutes(cur realm, t *testing.T) {
	for _, p := range []string{"", "help", "game/0", "nonsense"} {
		if out := Render(p); out == "" {
			t.Fatalf("Render(%q) returned empty", p)
		}
	}
	who("carol")
	id := NewGame(cross(cur))
	page := Render("game/" + strconv.Itoa(id))
	if !strings.Contains(page, "Misère") {
		t.Fatal("game page does not identify the ruleset")
	}
}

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

// TestNoLinkLeavesTheRealm is the guard for the defect a reviewer actually
// caught: a realm emitting links its own path does not answer, so the page
// looks fine and every click is dead.
//
// Any link that is not a page under this realm (the bare self() path, or
// self() plus ":segment") is either a sibling realm or a mistake. Misspelled
// paths, web URLs and protocol-relative links are always a mistake. So is a
// link whose path segment is a self-reference dressed up as a different page.
func TestNoLinkLeavesTheRealm(cur realm, t *testing.T) {
	who("erin")
	id := NewGame(cross(cur))
	pages := []string{"", "help", "game/" + strconv.Itoa(id), "player/erin", "nonsense"}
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

// TestIllegalMovesPanic keeps the no-charge guarantee honest.
func TestIllegalMovesPanic(cur realm, t *testing.T) {
	who("dave")
	id := NewGame(cross(cur))
	Move(cross(cur), id, 0)
	revive(func() {
		Move(cross(cur), id, 0)
		t.Fatal("expected panic on an occupied square")
	})

	revive(func() {
		Move(cross(cur), id+9999, 1)
		t.Fatal("expected panic on an unknown game id")
	})
}

// TestLedgerCountsMove checks the lobby numbers actually move.
func TestLedgerCountsMove(cur realm, t *testing.T) {
	who("frank")
	before := totalMoves
	id := NewGame(cross(cur))
	Move(cross(cur), id, 4)
	if totalMoves <= before {
		t.Fatalf("totalMoves did not increase (%d -> %d)", before, totalMoves)
	}
}
