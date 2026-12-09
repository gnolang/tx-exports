package wordle

import (
	"strings"
	"testing"
	"time"
)

func TestGuessFlow(cur realm, t *testing.T) {
	ans := answerFor(day())
	pat := Guess(cur, "zzzzz")
	if pat != "....." {
		t.Fatalf("got %s", pat)
	}
	if Guess(cur, ans) != "GGGGG" {
		t.Fatal("expected win")
	}
	out := Render("")
	if !strings.Contains(out, "streak 1") {
		t.Fatalf("render: %s", out)
	}
	_ = time.Now
}
