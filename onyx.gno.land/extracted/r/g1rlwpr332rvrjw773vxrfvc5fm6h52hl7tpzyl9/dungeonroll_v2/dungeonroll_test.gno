package dungeonroll_v2

import (
	"strings"
	"testing"
)

func resetGameState() {
	runs = make(map[string]*RunState)
	bestScore = make(map[string]int)
	bestFloor = make(map[string]int)
	totalRuns = 0
	worldBossHP = worldBossMaxHP
	worldBossSlays = 0
	lastBossSlayer = ""
}

func TestStartRunAndPlayBatch(cur realm, t *testing.T) {
	resetGameState()

	StartRun(cross(cur))
	if totalRuns != 1 {
		t.Fatalf("expected 1 total run, got %d", totalRuns)
	}

	PlayBatch(cross(cur), "fsgs")

	if worldBossHP >= worldBossMaxHP {
		t.Fatalf("expected world boss HP to decrease after batch combat")
	}

	home := Render("")
	if !strings.Contains(home, "<svg") || !strings.Contains(home, "SHARED TAVERN DRAGON BOSS") {
		t.Fatalf("expected inline SVG world boss card in render, got:\n%s", home)
	}
}

func TestWorldBossSlayRespawns(cur realm, t *testing.T) {
	resetGameState()
	worldBossHP = 5
	StartRun(cross(cur))
	TakeAction(cross(cur), "strike")

	if worldBossSlays != 1 {
		t.Fatalf("expected 1 world boss slay, got %d", worldBossSlays)
	}
	if worldBossHP != worldBossMaxHP {
		t.Fatalf("expected world boss HP to reset to %d, got %d", worldBossMaxHP, worldBossHP)
	}
}

func TestLeaderboardAndWorldJSON(cur realm, t *testing.T) {
	resetGameState()
	recordBest("g1testplayer12345", 150, 4)
	recordBest("g1testplayer67890", 200, 5)

	lb := GetLeaderboardJSON()
	if !strings.Contains(lb, `"score":200`) || !strings.Contains(lb, `"score":150`) {
		t.Fatalf("expected both scores in leaderboard JSON, got: %s", lb)
	}

	wj := GetWorldJSON()
	if !strings.Contains(wj, `"bossMaxHp":250`) {
		t.Fatalf("expected bossMaxHp in world JSON, got: %s", wj)
	}
}
