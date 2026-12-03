package dungeonroll

import (
	"strings"
	"testing"
)

func resetGameState() {
	runs = make(map[string]*RunState)
	bestScore = make(map[string]int)
	bestFloor = make(map[string]int)
	totalRuns = 0
}

func TestStartRunAndStrike(cur realm, t *testing.T) {
	resetGameState()

	StartRun(cross(cur))
	if totalRuns != 1 {
		t.Fatalf("expected 1 total run, got %d", totalRuns)
	}

	TakeAction(cross(cur), "focus")
	TakeAction(cross(cur), "strike")

	home := Render("")
	if !strings.Contains(home, "DungeonRoll") {
		t.Fatalf("expected DungeonRoll heading in render, got:\n%s", home)
	}
}

func TestGuardAndHeal(cur realm, t *testing.T) {
	resetGameState()

	StartRun(cross(cur))
	TakeAction(cross(cur), "guard")
	TakeAction(cross(cur), "heal")

	if len(runs) != 1 {
		t.Fatalf("expected 1 active run")
	}
}

func TestLeaderboardJSON(cur realm, t *testing.T) {
	resetGameState()
	recordBest("g1testplayer12345", 150, 4)
	recordBest("g1testplayer67890", 200, 5)

	lb := GetLeaderboardJSON()
	if !strings.Contains(lb, `"score":200`) || !strings.Contains(lb, `"score":150`) {
		t.Fatalf("expected both scores in leaderboard JSON, got: %s", lb)
	}
}
