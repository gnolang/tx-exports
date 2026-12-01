// Realm read-path tests: drive the package-level board directly, then
// exercise the realm's view functions and Render pages. The write path
// (PostQuest/ClaimQuest/... with cur + coins) is covered end-to-end on
// gnodev with real gnokey calls (see scripts/verify.sh).
package tavernboard

import (
	"strings"
	"testing"

	questboard "gno.land/p/g18823sy3l30j4tvsaezz0al60npwgwxtqg5p6k8/tavernboard"
)

func resetBoard() {
	board = questboard.NewBoard()
}

func TestRealmViews(t *testing.T) {
	resetBoard()
	id1, err := board.Post("g1alice", "Fetch moonwater", "Bring 3 vials", 2_000_000, 1_700_000_000)
	if err != nil {
		t.Fatalf("post 1: %v", err)
	}
	id2, err := board.Post("g1bob", "Sweep the floor", "Broom provided", 1_500_000, 1_700_000_000)
	if err != nil {
		t.Fatalf("post 2: %v", err)
	}
	if err := board.Claim("g1carol", id1); err != nil {
		t.Fatalf("claim: %v", err)
	}

	q := GetQuest(id1)
	if q.Title != "Fetch moonwater" || q.Claimer != "g1carol" {
		t.Fatalf("GetQuest mismatch: %+v", q)
	}
	if got := len(ListQuests()); got != 2 {
		t.Fatalf("ListQuests = %d, want 2", got)
	}
	if got := len(OpenQuests()); got != 1 {
		t.Fatalf("OpenQuests = %d, want 1", got)
	}
	c := BoardCounts()
	if c.Total != 2 || c.Open != 1 || c.Claimed != 1 || c.Done != 0 || c.Cancelled != 0 {
		t.Fatalf("BoardCounts = %+v", c)
	}
	if _, _, err := board.Complete("g1alice", id1, 1_700_000_100); err != nil {
		t.Fatalf("complete: %v", err)
	}
	s := MyStats("g1carol")
	if s.Completed != 1 || s.Earned != 2_000_000 {
		t.Fatalf("MyStats = %+v", s)
	}
	lb := Leaderboard()
	if len(lb) != 1 || lb[0].Completed != 1 {
		t.Fatalf("Leaderboard = %+v", lb)
	}
	_ = id2
}

func TestRenderBoard(t *testing.T) {
	resetBoard()
	if _, err := board.Post("g1alice", "Fetch moonwater", "Bring 3 vials", 2_000_000, 1_700_000_000); err != nil {
		t.Fatalf("post: %v", err)
	}
	out := Render("")
	for _, want := range []string{"Tavern Quest Board", "Fetch moonwater", "2 GNOT", "Open quests"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render(board) missing %q:\n%s", want, out)
		}
	}
}

func TestRenderQuestAndEscaping(t *testing.T) {
	resetBoard()
	id, err := board.Post("g1alice", "Evil | [x](https://evil.example) <script>", "# Hijack\n> quote\nplain work", 1_000_000, 1_700_000_000)
	if err != nil {
		t.Fatalf("post: %v", err)
	}
	out := Render("quest/" + itoa(id))
	for _, bad := range []string{"<script>", "[x](https://evil.example)", "\n# Hijack", "\n> quote"} {
		if strings.Contains(out, bad) {
			t.Fatalf("Render(quest) leaked unescaped %q:\n%s", bad, out)
		}
	}
	for _, want := range []string{`Evil \|`, `\[x\]`, "&lt;script>", `\# Hijack`, `\> quote`, "1 GNOT"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render(quest) missing escaped %q:\n%s", want, out)
		}
	}
	// Board page must not break its table on the injected pipe either.
	b := Render("")
	if !strings.Contains(b, `Evil \|`) {
		t.Fatalf("Render(board) did not escape injected pipe:\n%s", b)
	}
}

func TestRenderLeaderboardAndHelp(t *testing.T) {
	resetBoard()
	id, err := board.Post("g1alice", "Fetch moonwater", "Bring 3 vials", 2_000_000, 1_700_000_000)
	if err != nil {
		t.Fatalf("post: %v", err)
	}
	if err := board.Claim("g1carol", id); err != nil {
		t.Fatalf("claim: %v", err)
	}
	if _, _, err := board.Complete("g1alice", id, 1_700_000_100); err != nil {
		t.Fatalf("complete: %v", err)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, "Tavern Leaderboard") || !strings.Contains(lb, "2 GNOT") {
		t.Fatalf("Render(leaderboard) missing content:\n%s", lb)
	}
	help := Render("help")
	for _, want := range []string{"How to play", "PostQuest", "ClaimQuest", "CompleteQuest", "gnokey maketx call"} {
		if !strings.Contains(help, want) {
			t.Fatalf("Render(help) missing %q:\n%s", want, help)
		}
	}
	if got := Render("nonsense"); !strings.Contains(got, "Tavern Quest Board") {
		t.Fatalf("Render(unknown) should fall back to board, got:\n%s", got)
	}
}
