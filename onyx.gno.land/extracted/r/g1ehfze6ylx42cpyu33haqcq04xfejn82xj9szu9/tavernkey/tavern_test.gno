package tavernkey

import "testing"

func TestValidRoute(t *testing.T) {
	if !validRoute("RRDDDDLLRRRRU") {
		t.Fatal("expected the sample run to succeed")
	}
	for _, bad := range []string{"", "U", "RRDDDDRRU", "RRDDDDLLRRRRUR", "RRX"} {
		if validRoute(bad) {
			t.Fatalf("accepted invalid route %q", bad)
		}
	}
}

func TestCompleteCountsOnlyAcceptedRoutes(cur realm, t *testing.T) {
	start := clears
	if Complete(cross(cur), "RRDDDDRRU") || clears != start {
		t.Fatal("the locked gate must not change the count")
	}
	if !Complete(cross(cur), "RRDDDDLLRRRRU") || clears != start+1 {
		t.Fatal("the valid run must count once")
	}
	if Complete(cross(cur), "RRDDDDLLRRRRUR") || clears != start+1 {
		t.Fatal("a route that continues after the exit must not change the count")
	}
}
