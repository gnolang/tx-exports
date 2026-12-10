// Unit tests for Tavern Bounties.
//
// These tests cover the pure logic (status names, markdown escaping,
// stats, listing, Render pages) by manipulating realm state directly.
// The full multi-user escrow flows — posting with real coins, claiming,
// proof, release, cancel, timeout — are covered by the filetests in
// filetests/, which run against the real VM with a banker and caller
// control (see gno-testing.md).
package tavernbounties

import (
	"testing"
)

// resetBoard clears realm state so each test starts fresh.
func resetBoard() {
	bounties = make(map[uint64]*Bounty)
	nextID = 1
}

// seedBounty inserts a bounty directly into state (bypassing the
// payment path, which the filetests cover).
func seedBounty(id uint64, status int, reward int64) {
	bounties[id] = &Bounty{
		ID:          id,
		Poster:      address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf"),
		Hunter:      address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"),
		Title:       "Seed job",
		Description: "seeded for tests",
		Reward:      reward,
		Deadline:    1000,
		Status:      status,
	}
	if id >= nextID {
		nextID = id + 1
	}
}

func TestStatusName(t *testing.T) {
	cases := []struct {
		status int
		want   string
	}{
		{StatusOpen, "open"},
		{StatusClaimed, "claimed"},
		{StatusProofSubmitted, "proof submitted"},
		{StatusDone, "done"},
		{StatusCancelled, "cancelled"},
		{99, "unknown"},
	}
	for _, c := range cases {
		if got := StatusName(c.status); got != c.want {
			t.Fatalf("StatusName(%d) = %q, want %q", c.status, got, c.want)
		}
	}
}

func TestEscapeTextNeutralizesMarkdown(t *testing.T) {
	in := "# Heading [link](http://evil) *bold* `code` <script>"
	want := "\\# Heading \\[link\\]\\(http://evil\\) \\*bold\\* \\`code\\` \\<script\\>"
	out := escapeText(in)
	if out != want {
		t.Fatalf("escapeText(%q) = %q, want %q", in, out, want)
	}
	// The raw link construct must not survive as a contiguous substring.
	if contains(out, "[link](http://evil)") {
		t.Fatalf("escapeText left a raw link in %q", out)
	}
}

func TestEscapeTextLeavesPlainTextAlone(t *testing.T) {
	if got := escapeText("Fix the tavern sign"); got != "Fix the tavern sign" {
		t.Fatalf("plain text changed: %q", got)
	}
}

func TestBoardStats(t *testing.T) {
	resetBoard()
	seedBounty(1, StatusOpen, 100)
	seedBounty(2, StatusClaimed, 200)
	seedBounty(3, StatusProofSubmitted, 300)
	seedBounty(4, StatusDone, 400)
	seedBounty(5, StatusCancelled, 500)
	s := boardStats()
	if s.Total != 5 {
		t.Fatalf("total = %d, want 5", s.Total)
	}
	if s.Open != 1 {
		t.Fatalf("open = %d, want 1", s.Open)
	}
	if s.Claimed != 2 {
		t.Fatalf("claimed = %d, want 2 (claimed + proof submitted)", s.Claimed)
	}
	if s.Done != 1 {
		t.Fatalf("done = %d, want 1", s.Done)
	}
	if s.Cancelled != 1 {
		t.Fatalf("cancelled = %d, want 1", s.Cancelled)
	}
	// Only open/claimed/proof-submitted rewards are locked.
	if s.Locked != 600 {
		t.Fatalf("locked = %d, want 600", s.Locked)
	}
}

func TestLockedTotal(t *testing.T) {
	resetBoard()
	if lockedTotal() != 0 {
		t.Fatal("empty board must lock 0")
	}
	seedBounty(1, StatusOpen, 100)
	seedBounty(2, StatusDone, 200)
	if lockedTotal() != 100 {
		t.Fatalf("lockedTotal = %d, want 100", lockedTotal())
	}
}

func TestListBountiesOrder(t *testing.T) {
	resetBoard()
	seedBounty(2, StatusOpen, 200)
	seedBounty(1, StatusOpen, 100)
	seedBounty(3, StatusOpen, 300)
	list := listBounties()
	if len(list) != 3 {
		t.Fatalf("len = %d, want 3", len(list))
	}
	if list[0].ID != 1 || list[1].ID != 2 || list[2].ID != 3 {
		t.Fatalf("not in ID order: %d %d %d", list[0].ID, list[1].ID, list[2].ID)
	}
}

func TestRenderBoard(t *testing.T) {
	resetBoard()
	seedBounty(1, StatusOpen, 1000)
	out := Render("/")
	if !contains(out, "Tavern Bounties") {
		t.Fatal("board must carry the title")
	}
	if !contains(out, "Seed job") {
		t.Fatal("board must list the bounty title")
	}
	if !contains(out, "1000 ugnot") {
		t.Fatal("board must show the reward")
	}
	if !contains(out, "open") {
		t.Fatal("board must show the status")
	}
}

func TestRenderBoardEmpty(t *testing.T) {
	resetBoard()
	out := Render("/")
	if !contains(out, "No bounties yet") {
		t.Fatal("empty board must say so")
	}
}

func TestRenderBountyDetail(t *testing.T) {
	resetBoard()
	seedBounty(7, StatusClaimed, 250)
	out := Render("/bounty/7")
	if !contains(out, "Seed job") {
		t.Fatal("detail must show the title")
	}
	if !contains(out, "claimed") {
		t.Fatal("detail must show the status")
	}
	if !contains(out, "250 ugnot") {
		t.Fatal("detail must show the reward")
	}
	if !contains(out, "seeded for tests") {
		t.Fatal("detail must show the description")
	}
}

func TestRenderBountyDetailEscapesTitle(t *testing.T) {
	resetBoard()
	bounties[1] = &Bounty{
		ID:     1,
		Poster: address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf"),
		Title:  "# Fake heading [x](http://evil)",
		Reward: 10,
		Status: StatusOpen,
	}
	nextID = 2
	out := Render("/bounty/1")
	if contains(out, "[x](http://evil)") {
		t.Fatal("detail page must escape the title link")
	}
	if !contains(out, "\\# Fake heading") {
		t.Fatal("detail page must show the escaped title")
	}
	if !contains(out, "Fake heading") {
		t.Fatal("detail page must still show the title text")
	}
}

func TestRenderProofShown(t *testing.T) {
	resetBoard()
	b := &Bounty{
		ID:     1,
		Poster: address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf"),
		Hunter: address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"),
		Title:  "Job",
		Reward: 10,
		Status: StatusProofSubmitted,
		Proof:  "photo proof here",
	}
	bounties[1] = b
	nextID = 2
	out := Render("/bounty/1")
	if !contains(out, "photo proof here") {
		t.Fatal("detail must show the submitted proof")
	}
}

func TestRenderHelp(t *testing.T) {
	out := Render("/help")
	for _, word := range []string{"Post", "Claim", "Proof", "Release", "Cancel", "Timeout"} {
		if !contains(out, word) {
			t.Fatalf("help page must mention %q", word)
		}
	}
}

func TestRenderUnknownBounty(t *testing.T) {
	resetBoard()
	out := Render("/bounty/999999")
	if !contains(out, "Not found") {
		t.Fatal("unknown bounty must render a not-found page")
	}
}

func TestRenderBadPath(t *testing.T) {
	resetBoard()
	out := Render("/bounty/not-a-number")
	if !contains(out, "Not found") {
		t.Fatal("non-numeric bounty id must render a not-found page")
	}
}

// contains reports whether s contains sub (strings.Contains equivalent,
// kept local so the test file needs no extra import).
func contains(s, sub string) bool {
	if sub == "" {
		return true
	}
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
