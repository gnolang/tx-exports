package firststeps

import "testing"

func TestGreet(t *testing.T) {
	if got := Greet("Zoë"); got != "Hello, Zoë!" {
		t.Fatal(got)
	}
}

func TestRenderBeforeProve(t *testing.T) {
	if Render("") == "" {
		t.Fatal("empty render")
	}
}
