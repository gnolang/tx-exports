package questboard

import (
	"strings"
	"testing"
)

var (
	alice = address("g1708vmlgk7m5l4run0c4jzgpm6m2vnascgmxgx6") // test poster
	bob   = address("g17dvvky49vjqj6a4cjhwcvzctteqjm9stee000h") // test adventurer
	carol = address("g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r") // test bystander
)

func resetBoard() {
	quests = nil
	nextID = 1
}

func TestPostQuest(cur realm, t *testing.T) {
	resetBoard()
	testing.SetOriginCaller(alice)

	id := PostQuest(cross(cur), "Fix the tavern roof", "It leaks over the bar.")
	if id != 1 {
		t.Fatalf("first quest ID = %d, want 1", id)
	}
	if QuestCount() != 1 {
		t.Fatalf("QuestCount() = %d, want 1", QuestCount())
	}
	summary := GetQuest(1)
	if !strings.Contains(summary, "[open]") || !strings.Contains(summary, "Fix the tavern roof") {
		t.Fatalf("unexpected summary: %q", summary)
	}
}

func TestClaimAndComplete(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Slay the cellar rats", "There are many. Bring a broom.")

	testing.SetOriginCaller(bob)
	ClaimQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[claimed]") {
		t.Fatalf("after claim: %q", got)
	}

	// The assignee marks the quest complete.
	CompleteQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[done]") {
		t.Fatalf("after complete: %q", got)
	}
}

func TestCompleteByPoster(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	id := PostQuest(cross(cur), "Tune the bard's lute", "It is out of tune.")

	testing.SetOriginCaller(bob)
	ClaimQuest(cross(cur), id)

	// The poster may also confirm completion.
	testing.SetOriginCaller(alice)
	CompleteQuest(cross(cur), id)
	if got := GetQuest(id); !strings.Contains(got, "[done]") {
		t.Fatalf("after poster complete: %q", got)
	}
}

func TestRenderBoard(cur realm, t *testing.T) {
	resetBoard()

	testing.SetOriginCaller(alice)
	PostQuest(cross(cur), "Quest alpha", "First.")
	PostQuest(cross(cur), "Quest beta", "Second.")

	out := Render("")
	for _, want := range []string{"Quest Board", "Quest alpha", "Quest beta", "2 quests", "quest/1", "quest/2"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render(\"\") missing %q in:\n%s", want, out)
		}
	}

	detail := Render("quest/2")
	if !strings.Contains(detail, "Quest beta") || !strings.Contains(detail, "Second.") {
		t.Fatalf("Render(\"quest/2\") unexpected:\n%s", detail)
	}
}

// TODO(phase-2): negative-path tests (claim own quest, complete by
// bystander, double claim) once a panic-assertion helper is in place.
var _ = carol
