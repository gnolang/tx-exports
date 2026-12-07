package tavern_demo

import "testing"

func TestIncrement(cur realm, t *testing.T) {
got := Increment(cross(cur))
if got != 1 {
t.Fatalf("expected 1, got %d", got)
}
}
