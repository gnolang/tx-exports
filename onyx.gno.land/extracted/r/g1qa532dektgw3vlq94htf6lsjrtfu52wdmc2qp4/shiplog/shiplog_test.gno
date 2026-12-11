package shiplog

import (
	"strings"
	"testing"
)

// Realm state is shared across tests in one package run, so assertions
// use returned IDs and relative counts, never absolute emptiness.
func TestRegisterAndPost(cur realm, t *testing.T) {
	before := ProjectCount()
	id := RegisterProject(cross(cur), "ShipLog Demo", "proof of progress", "https://example.com/repo")
	if ProjectCount() != before+1 {
		t.Fatalf("project count did not increase")
	}
	uid := PostUpdate(cross(cur), "v0.1 shipped", "realm renders on gnoweb", "https://example.com/proof")
	if uid < 0 {
		t.Fatalf("bad update id")
	}
	page := Render("project/" + itoa(id))
	if !strings.Contains(page, "ShipLog Demo") || !strings.Contains(page, "v0.1 shipped") {
		t.Fatalf("project page missing content: %s", page)
	}
	if !strings.Contains(Render(""), "ShipLog") {
		t.Fatalf("board missing title")
	}
	if !strings.Contains(Render("stats"), "Projects:") {
		t.Fatalf("stats missing counts")
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	digits := ""
	for i > 0 {
		digits = string(rune('0'+i%10)) + digits
		i /= 10
	}
	return digits
}
