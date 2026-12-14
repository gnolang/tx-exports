package questboard

import (
	"strings"
	"testing"
)

var (
	testPoster = address("g1poster000000000000000000000000000000000")
	testSolver = address("g1solver000000000000000000000000000000000")
)

func resetState() {
	quests = nil
	points = map[address]int64{}
	leaderAddr = [leaderboardN]address{}
	leaderPts = [leaderboardN]int64{}
}

func TestFullQuestLifecycle(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	id := PostQuest(cross(cur), "Fix the tavern sign", "Photo proof, please")
	if id != 1 || QuestStatus(id) != StatusOpen {
		t.Fatalf("PostQuest id=%d status=%d", id, QuestStatus(id))
	}

	testing.SetRealm(testing.NewUserRealm(testSolver))
	ClaimQuest(cross(cur), id)
	if QuestStatus(id) != StatusClaimed {
		t.Fatalf("status after claim = %d", QuestStatus(id))
	}
	SubmitProof(cross(cur), id, "https://example.com/proof.jpg")
	if QuestStatus(id) != StatusSubmitted {
		t.Fatalf("status after proof = %d", QuestStatus(id))
	}

	testing.SetRealm(testing.NewUserRealm(testPoster))
	got := ApproveQuest(cross(cur), id)
	if got != PointsPerQuest || PointsOf(testSolver) != PointsPerQuest {
		t.Fatalf("points = %d, want %d", got, PointsPerQuest)
	}
	if QuestStatus(id) != StatusApproved {
		t.Fatalf("status after approve = %d", QuestStatus(id))
	}
	if leaderAddr[0] != testSolver {
		t.Fatalf("leaderboard top = %v, want solver", leaderAddr[0])
	}
	out := Render("")
	if !strings.Contains(out, "Fix the tavern sign") || !strings.Contains(out, "approved") {
		t.Fatalf("Render missing quest:\n%s", out)
	}
}

func TestCancelOpenQuest(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	id := PostQuest(cross(cur), "Quest", "")
	CancelQuest(cross(cur), id)
	if QuestStatus(id) != StatusCancelled {
		t.Fatalf("status after cancel = %d", QuestStatus(id))
	}
}

func TestCleanQuestInputRejectsEmptyTitle(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("empty title should panic")
		}
	}()
	cleanQuestInput("   ", "details")
}

func TestRenderEscapesUserInput(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(testPoster))
	PostQuest(cross(cur), "**bold** [x](http://evil.example)", "<script>alert(1)</script>")
	out := Render("")
	if strings.Contains(out, "**bold**") || strings.Contains(out, "<script>") {
		t.Fatalf("Render did not escape user input:\n%s", out)
	}
}

func TestCleanProofRejectsEmpty(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("empty proof should panic")
		}
	}()
	cleanProof("   ")
}

func TestStatusNames(t *testing.T) {
	if statusName(StatusOpen) != "open" || statusName(StatusApproved) != "approved" {
		t.Fatalf("status names wrong")
	}
}
