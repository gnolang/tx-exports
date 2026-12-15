package payouttavern

import (
	"strings"
	"testing"
)

func resetState() {
	bounties = make(map[uint64]*Bounty)
	nextID = 1
	reps = make(map[address]*Reputation)
	repOrder = nil
	paidTotal = 0
	refTotal = 0
}

func TestParseWeights(t *testing.T) {
	ws := parseWeights("50,30,20")
	if len(ws) != 3 || ws[0] != 50 || ws[1] != 30 || ws[2] != 20 {
		t.Fatalf("bad weights %v", ws)
	}
	if got := parseWeights("100"); len(got) != 1 || got[0] != 100 {
		t.Fatalf("single milestone weights %v", got)
	}
}

func TestParseWeightsRejectsBadSum(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic for weights summing to 90")
		}
	}()
	parseWeights("50,40")
}

func TestParseWeightsRejectsTooMany(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic for 6 milestones")
		}
	}()
	parseWeights("20,20,20,20,10,10")
}

func TestSplitPayout(t *testing.T) {
	h, c := splitPayout(1000000, 2000)
	if h != 800000 || c != 200000 {
		t.Fatalf("split 80/20 got %d/%d", h, c)
	}
	h, c = splitPayout(999, 3333)
	if h+c != 999 {
		t.Fatalf("split must conserve total, got %d+%d", h, c)
	}
	h, c = splitPayout(500, 0)
	if h != 500 || c != 0 {
		t.Fatalf("no-split got %d/%d", h, c)
	}
}

func TestParseTitles(t *testing.T) {
	titles := parseTitles("Draft,Revision,Publish", 3)
	if titles[1] != "Revision" {
		t.Fatalf("bad titles %v", titles)
	}
	def := parseTitles("", 2)
	if def[0] != "Milestone 1" || def[1] != "Milestone 2" {
		t.Fatalf("bad default titles %v", def)
	}
}

func TestStatusNames(t *testing.T) {
	if StatusName(StatusOpen) != "open" || StatusName(StatusDone) != "done" {
		t.Fatalf("bad status names")
	}
	if MilestoneStatusName(MilestoneProof) != "proof submitted" {
		t.Fatalf("bad milestone status name")
	}
}

func TestRenderEmptyBoard(t *testing.T) {
	resetState()
	out := Render("")
	if !strings.Contains(out, "Payout Tavern") || !strings.Contains(out, "No bounties yet") {
		t.Fatalf("empty board render missing content:\n%s", out)
	}
	if !strings.Contains(Render("help"), "AutoRelease") {
		t.Fatalf("help render missing AutoRelease")
	}
	if !strings.Contains(Render("leaderboard"), "Leaderboard") {
		t.Fatalf("leaderboard render missing title")
	}
	if !strings.Contains(Render("bounty/99"), "not found") {
		t.Fatalf("missing bounty should render not found")
	}
}

func TestRenderEscapesUserText(t *testing.T) {
	resetState()
	bounties[1] = &Bounty{
		ID: 1, Title: "[click](https://evil.example) | #pwn",
		Brief: "<script>alert(1)</script>", Total: 1000000, Locked: 1000000,
		Status:     StatusOpen,
		Milestones: []Milestone{{Title: "Draft", Weight: 100, Amount: 1000000, Score: -1}},
	}
	nextID = 2
	out := Render("bounty/1")
	if strings.Contains(out, "[click](https://evil.example)") {
		t.Fatalf("title link not escaped:\n%s", out)
	}
	// sanitize.Block line-escapes the HTML block opener so it never opens.
	if !strings.Contains(out, "\\<script>") {
		t.Fatalf("brief html opener not escaped:\n%s", out)
	}
}

func TestLeaderboardOrdering(t *testing.T) {
	resetState()
	a := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	b := address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	mustRep(a).Points = 80
	mustRep(b).Points = 190
	rows := make([]Reputation, 0, len(repOrder))
	for _, addr := range repOrder {
		rows = append(rows, *reps[addr])
	}
	if len(rows) != 2 {
		t.Fatalf("expected 2 reps")
	}
	out := Render("leaderboard")
	if strings.Index(out, b.String()) > strings.Index(out, a.String()) {
		t.Fatalf("leaderboard not sorted by points:\n%s", out)
	}
}

func TestGnotFormat(t *testing.T) {
	if gnot(2000000) != "2 GNOT" {
		t.Fatalf("gnot whole: %s", gnot(2000000))
	}
	if !strings.Contains(gnot(1500000), "1.5 GNOT") {
		t.Fatalf("gnot frac: %s", gnot(1500000))
	}
	if !strings.Contains(gnot(1), "0.000001 GNOT") {
		t.Fatalf("gnot dust: %s", gnot(1))
	}
}
