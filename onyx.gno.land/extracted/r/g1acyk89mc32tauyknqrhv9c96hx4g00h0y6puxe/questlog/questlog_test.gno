package questlog

import "testing"

func TestStreakRule(t *testing.T) {
	if got := nextStreak(100, 101, 5); got != 6 {
		t.Fatalf("yesterday should extend: got %d", got)
	}
	if got := nextStreak(90, 101, 5); got != 1 {
		t.Fatalf("gap should restart: got %d", got)
	}
	if got := nextStreak(-1, 101, 0); got != 1 {
		t.Fatalf("first check-in: got %d", got)
	}
}

func TestRank(t *testing.T) {
	if rank(30) != "Tavern Legend" || rank(7) != "Seasoned Adventurer" || rank(1) != "Newcomer" {
		t.Fatal("rank thresholds wrong")
	}
}

func TestQuestFlow(cur realm, t *testing.T) {
	id := StartQuest(cross(cur), "Ship Quest Log", "Deploy a realm and demo it", 1)
	if QuestCount() != 1 {
		t.Fatal("quest count")
	}
	if s := CheckIn(cross(cur), id, "realm written and tested", "https://github.com/feridinverien/questlog"); s != 1 {
		t.Fatalf("first streak = %d", s)
	}
	CompleteQuest(cross(cur), id)
	if !quests[id].Completed {
		t.Fatal("should be completed")
	}
	if Render("") == "" || GetQuest(id) == "" {
		t.Fatal("render/get empty")
	}
}
