package tavernstreak

import (
	"strings"
	"testing"
)

const (
	alice address = "g1ln3se473gxpyvptx28747cphtgv69fys4a2740"
	bob   address = "g1p3e8cpuxcszugr9nj7p9he7h8s8g6ejz0eg47k"
	carol address = "g10fktmuvfusf2eknm5da57gqf8kmpk6rx5pvyn3"
)

func resetState() {
	users = make(map[address]userState)
	allowances = make(map[string]int64)
	totalSupply = 0
	totalCheckins = 0
}

func TestCheckInStreak(t *testing.T) {
	resetState()
	streak, earned := checkInOnDay(alice, 100)
	if streak != 1 || earned != 10 {
		t.Fatalf("day 100: got streak=%d earned=%d, want 1, 10", streak, earned)
	}
	streak, earned = checkInOnDay(alice, 101)
	if streak != 2 || earned != 12 {
		t.Fatalf("day 101: got streak=%d earned=%d, want 2, 12", streak, earned)
	}
	// Gap resets the streak.
	streak, earned = checkInOnDay(alice, 105)
	if streak != 1 || earned != 10 {
		t.Fatalf("day 105 (gap): got streak=%d earned=%d, want 1, 10", streak, earned)
	}
	if got := TotalCheckins(); got != 3 {
		t.Fatalf("TotalCheckins = %d, want 3", got)
	}
	if got := TotalSupply(); got != 32 {
		t.Fatalf("TotalSupply = %d, want 32", got)
	}
	if got := BalanceOf(alice); got != 32 {
		t.Fatalf("BalanceOf(alice) = %d, want 32", got)
	}
	if got := StreakOf(alice); got != 1 {
		t.Fatalf("StreakOf(alice) = %d, want 1", got)
	}
	if got := CheckinsOf(alice); got != 3 {
		t.Fatalf("CheckinsOf(alice) = %d, want 3", got)
	}
}

func TestMovePoints(t *testing.T) {
	resetState()
	checkInOnDay(alice, 100)
	checkInOnDay(alice, 101) // alice has 22
	movePoints(alice, bob, 7)
	if got := BalanceOf(alice); got != 15 {
		t.Fatalf("alice balance = %d, want 15", got)
	}
	if got := BalanceOf(bob); got != 7 {
		t.Fatalf("bob balance = %d, want 7", got)
	}
	// Total supply is unchanged by transfers.
	if got := TotalSupply(); got != 22 {
		t.Fatalf("TotalSupply = %d, want 22", got)
	}
}

func TestAllowanceKey(t *testing.T) {
	resetState()
	allowances[allowanceKey(alice, bob)] = 5
	if got := Allowance(alice, bob); got != 5 {
		t.Fatalf("Allowance = %d, want 5", got)
	}
	if got := Allowance(bob, alice); got != 0 {
		t.Fatalf("reverse Allowance = %d, want 0", got)
	}
}

func TestLeaderboardOrder(t *testing.T) {
	resetState()
	checkInOnDay(alice, 100) // 10 pts
	checkInOnDay(bob, 100)
	checkInOnDay(bob, 101) // bob 22 pts
	checkInOnDay(carol, 100)
	movePoints(carol, alice, 5) // alice 15, carol 5
	lb := Leaderboard(10)
	lines := strings.Split(lb, "\n")
	if len(lines) < 3 {
		t.Fatalf("leaderboard has %d lines, want >= 3: %q", len(lines), lb)
	}
	if !strings.HasPrefix(lines[0], "1. g1p3e8cpuxcszugr9nj7p9he7h8s8g6ejz0eg47k") {
		t.Fatalf("rank 1 wrong: %q", lines[0])
	}
	if !strings.HasPrefix(lines[1], "2. g1ln3se473gxpyvptx28747cphtgv69fys4a2740") {
		t.Fatalf("rank 2 wrong: %q", lines[1])
	}
	if !strings.Contains(lb, "points=22") || !strings.Contains(lb, "points=15") {
		t.Fatalf("leaderboard missing point totals: %q", lb)
	}
	js := LeadersJSON(2)
	if !strings.HasPrefix(js, "[{\"addr\":\"g1p3e8cpuxcszugr9nj7p9he7h8s8g6ejz0eg47k\"") {
		t.Fatalf("LeadersJSON wrong: %q", js)
	}
}

func TestRender(t *testing.T) {
	resetState()
	checkInOnDay(alice, 100)
	home := Render("")
	if !strings.Contains(home, "Tavern Streak") {
		t.Fatalf("home missing title: %q", home)
	}
	if !strings.Contains(home, "g1ln3se473gxpyvptx28747cphtgv69fys4a2740") {
		t.Fatalf("home missing alice: %q", home)
	}
	page := Render("user/g1ln3se473gxpyvptx28747cphtgv69fys4a2740")
	if !strings.Contains(page, "Streak: 1") || !strings.Contains(page, "Points: 10") {
		t.Fatalf("user page wrong: %q", page)
	}
	if got := Render("user/<script>alert(1)</script>"); got != "404\n" {
		t.Fatalf("injection path not rejected: %q", got)
	}
	if got := Render("bogus/path"); got != "404\n" {
		t.Fatalf("bogus path not 404: %q", got)
	}
}

func TestUserJSON(t *testing.T) {
	resetState()
	checkInOnDay(alice, 100)
	checkInOnDay(alice, 101)
	js := UserJSON(alice)
	if !strings.Contains(js, "\"streak\":2") || !strings.Contains(js, "\"points\":22") {
		t.Fatalf("UserJSON wrong: %q", js)
	}
}
