package meteor3

import (
	"strings"
	"testing"
)

func TestRenderEmpty(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "# Meteor Rush") {
		t.Fatalf("missing title, got: %s", out)
	}
	if !strings.Contains(out, "No runs yet") {
		t.Fatalf("missing empty board note, got: %s", out)
	}
	if !strings.Contains(out, "| Raven | 50 GNOT |") {
		t.Fatalf("missing character table, got: %s", out)
	}
	if !strings.Contains(out, "meteor-rush-eight.vercel.app") {
		t.Fatalf("missing play link, got: %s", out)
	}
}

func TestRenderBadDayID(t *testing.T) {
	out := Render("daily/not-a-day")
	if !strings.Contains(out, "Bad day id") {
		t.Fatalf("expected bad day id, got: %s", out)
	}
}

func TestRenderHelp(t *testing.T) {
	out := Render("help")
	if !strings.Contains(out, "daily/METEOR-YYYY-MM-DD") {
		t.Fatalf("missing help paths, got: %s", out)
	}
}

func TestRenderUnknown(t *testing.T) {
	out := Render("bogus/path")
	if !strings.Contains(out, "Unknown path") {
		t.Fatalf("expected unknown path, got: %s", out)
	}
}

func TestRenderPlayer(t *testing.T) {
	out := Render("player/g1alice00000000000000000000000000000000000")
	if !strings.Contains(out, "| astra | yes |") {
		t.Fatalf("astra should be free/owned, got: %s", out)
	}
	if !strings.Contains(out, "| raven | no |") {
		t.Fatalf("raven should be unowned, got: %s", out)
	}
	if !strings.Contains(out, "Continue credits: 0") {
		t.Fatalf("missing continue credits, got: %s", out)
	}
}

func TestRenderPlayerEmpty(t *testing.T) {
	out := Render("player/")
	if !strings.Contains(out, "Bad player path") {
		t.Fatalf("expected bad player path, got: %s", out)
	}
}
