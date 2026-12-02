package tavern

import (
	"strconv"
	"strings"
	"testing"
)

var alice address // empty test address (zero value)

func TestPostValid(t *testing.T) {
	id, err := postInternal("Hello, tavern!", alice)
	if err != nil {
		t.Fatalf("postInternal valid: unexpected error %s", err.Error())
	}
	p, ok := GetPost(id)
	if !ok {
		t.Fatalf("GetPost(%d): not found", id)
	}
	if p.Text != "Hello, tavern!" {
		t.Errorf("GetPost text: got %q, want %q", p.Text, "Hello, tavern!")
	}
	if p.TotalTip != 0 || p.TipCount != 0 {
		t.Errorf("new post: got tip %d count %d, want 0 0", p.TotalTip, p.TipCount)
	}
}

func TestPostEmptyRejected(t *testing.T) {
	if _, err := postInternal("", alice); err == nil {
		t.Error("expected error for empty post, got nil")
	}
}

func TestPostTooLongRejected(t *testing.T) {
	s := ""
	for i := 0; i < 281; i++ {
		s += "a"
	}
	if _, err := postInternal(s, alice); err == nil {
		t.Error("expected error for 281-rune post, got nil")
	}
}

func TestPostControlCharRejected(t *testing.T) {
	if _, err := postInternal("bad\x01text", alice); err == nil {
		t.Error("expected error for control character, got nil")
	}
}

func TestTipBelowMinimumRejected(t *testing.T) {
	id, err := postInternal("Tip me, please", alice)
	if err != nil {
		t.Fatalf("setup post: %s", err.Error())
	}
	if err := tipInternal(id, 0, alice); err == nil {
		t.Error("expected error for 0 tip, got nil")
	}
	if err := tipInternal(id, 999999, alice); err == nil {
		t.Error("expected error for 999999 ugnot tip (< 1 GNOT), got nil")
	}
}

func TestTipNonexistentRejected(t *testing.T) {
	if err := tipInternal(999999, 1000000, alice); err == nil {
		t.Error("expected error for tip to missing post, got nil")
	}
}

func TestTipAddsToTotal(t *testing.T) {
	id, err := postInternal("Worth tipping", alice)
	if err != nil {
		t.Fatalf("setup post: %s", err.Error())
	}
	if err := tipInternal(id, 1000000, alice); err != nil {
		t.Fatalf("tip 1 GNOT: %s", err.Error())
	}
	if err := tipInternal(id, 2500000, alice); err != nil {
		t.Fatalf("tip 2.5 GNOT: %s", err.Error())
	}
	p, _ := GetPost(id)
	if p.TotalTip != 3500000 {
		t.Errorf("TotalTip: got %d, want 3500000", p.TotalTip)
	}
	if p.TipCount != 2 {
		t.Errorf("TipCount: got %d, want 2", p.TipCount)
	}
}

func TestLeaderboardOrder(t *testing.T) {
	// Distinctly large tips so earlier tests' posts (<= 3.5 GNOT) cannot
	// outrank these, whatever order tests run in.
	idA, _ := postInternal("Leader A", alice)
	idB, _ := postInternal("Leader B", alice)
	idC, _ := postInternal("Leader C", alice)
	tipInternal(idA, 50000000, alice) // 50 GNOT
	tipInternal(idB, 10000000, alice) // 10 GNOT
	tipInternal(idC, 30000000, alice) // 30 GNOT
	top := TopPosts(3)
	if len(top) != 3 {
		t.Fatalf("TopPosts(3): got %d posts, want 3", len(top))
	}
	if top[0].ID != idA || top[1].ID != idC || top[2].ID != idB {
		t.Errorf("TopPosts order: got #%d #%d #%d, want #%d #%d #%d",
			top[0].ID, top[1].ID, top[2].ID, idA, idC, idB)
	}
}

func TestListPostsOrder(t *testing.T) {
	id1, _ := postInternal("First in order", alice)
	id2, _ := postInternal("Second in order", alice)
	all := ListPosts(0)
	if len(all) < 2 {
		t.Fatalf("ListPosts: got %d posts, want >= 2", len(all))
	}
	last := all[len(all)-2:]
	if last[0].ID != id1 || last[1].ID != id2 {
		t.Errorf("ListPosts order: last two got #%d #%d, want #%d #%d",
			last[0].ID, last[1].ID, id1, id2)
	}
}

func TestRenderContainsPost(t *testing.T) {
	id, _ := postInternal("Tavern special 12345", alice)
	_ = id
	page := Render("")
	if !strings.Contains(page, "Tavern special 12345") {
		t.Error("Render board: post text not found")
	}
	if !strings.Contains(page, "Tavern Board") {
		t.Error("Render board: title not found")
	}
}

func TestRenderPostPage(t *testing.T) {
	id, _ := postInternal("Single post page 67890", alice)
	page := Render("post/" + strconv.Itoa(id))
	if !strings.Contains(page, "Single post page 67890") {
		t.Error("Render post page: post text not found")
	}
	missing := Render("post/999999")
	if !strings.Contains(missing, "not found") {
		t.Error("Render missing post: expected 'not found'")
	}
}

func TestTopPostsLimit(t *testing.T) {
	one := TopPosts(1)
	if len(one) != 1 {
		t.Errorf("TopPosts(1): got %d, want 1", len(one))
	}
	all := TopPosts(0)
	if len(all) != PostCount() {
		t.Errorf("TopPosts(0): got %d, want PostCount %d", len(all), PostCount())
	}
}

func TestFormatGNOT(t *testing.T) {
	if got := formatGNOT(0); got != "0" {
		t.Errorf("formatGNOT(0): got %q, want 0", got)
	}
	if got := formatGNOT(1000000); got != "1" {
		t.Errorf("formatGNOT(1e6): got %q, want 1", got)
	}
	if got := formatGNOT(3500000); got != "3.5" {
		t.Errorf("formatGNOT(3.5e6): got %q, want 3.5", got)
	}
	if got := formatGNOT(1000001); got != "1.000001" {
		t.Errorf("formatGNOT(1000001): got %q, want 1.000001", got)
	}
	if got := formatGNOT(500000); got != "0.5" {
		t.Errorf("formatGNOT(500000): got %q, want 0.5", got)
	}
}
