package shelfprice

import (
	"strings"
	"testing"
)

func TestAddAndRender(cur realm, t *testing.T) {
	id := AddPost(cross(cur), "USB-C cable 1m", 29, "seen in store")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	if Count() != 1 {
		t.Fatalf("expected count 1, got %d", Count())
	}
	out := Render("")
	if !strings.Contains(out, "USB-C cable 1m") || !strings.Contains(out, "29") {
		t.Fatalf("render missing post: %s", out)
	}
}

func TestMarkdownInjectionCleaned(cur realm, t *testing.T) {
	AddPost(cross(cur), "a|b # c", 5, "x|y")
	out := Render("")
	if strings.Contains(out, "a|b") {
		t.Fatalf("pipe not cleaned: %s", out)
	}
}
