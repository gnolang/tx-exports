package probe

import (
	"strings"
	"testing"
)

func TestProbe(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))
	if id := Note(cross(cur), "hello"); id != 1 {
		t.Fatalf("id %d", id)
	}
	msg, _ := revive(func() { Note(cross(cur), "Hello") }).(string)
	if !strings.HasPrefix(msg, "REFUSED") {
		t.Fatalf("not refused: %q", msg)
	}
	if got := Render("count?text=abc"); !strings.Contains(got, "OK: 3 letters") {
		t.Fatalf("count: %s", got)
	}
	if got := Render("boom"); !strings.HasPrefix(got, "# Recovered") {
		t.Fatalf("boom: %s", got)
	}
	if got := Render(""); !strings.Contains(got, "1 notes") {
		t.Fatalf("home: %s", got)
	}
}
