package questlib

import "testing"

func TestStatusString(t *testing.T) {
	cases := map[Status]string{
		StatusOpen:      "Open",
		StatusClaimed:   "Claimed",
		StatusSubmitted: "Submitted",
		StatusCompleted: "Completed",
		StatusCancelled: "Cancelled",
		Status(99):      "Unknown",
	}
	for status, want := range cases {
		if got := status.String(); got != want {
			t.Errorf("Status(%d).String() = %q, want %q", int(status), got, want)
		}
	}
}

func TestTerminal(t *testing.T) {
	if !StatusCompleted.IsTerminal() || !StatusCancelled.IsTerminal() {
		t.Error("Completed and Cancelled must be terminal")
	}
	for _, s := range []Status{StatusOpen, StatusClaimed, StatusSubmitted} {
		if s.IsTerminal() {
			t.Errorf("%s must not be terminal", s)
		}
	}
}

func TestTransitions(t *testing.T) {
	allowed := [][2]Status{
		{StatusOpen, StatusClaimed},
		{StatusOpen, StatusCancelled},
		{StatusClaimed, StatusSubmitted},
		{StatusClaimed, StatusCancelled},
		{StatusSubmitted, StatusCompleted},
	}
	for _, pair := range allowed {
		if !CanTransition(pair[0], pair[1]) {
			t.Errorf("expected %s -> %s to be allowed", pair[0], pair[1])
		}
	}

	forbidden := [][2]Status{
		{StatusOpen, StatusOpen},
		{StatusOpen, StatusSubmitted},
		{StatusOpen, StatusCompleted},
		{StatusClaimed, StatusOpen},
		{StatusClaimed, StatusCompleted},
		{StatusSubmitted, StatusOpen},
		{StatusSubmitted, StatusClaimed},
		{StatusSubmitted, StatusCancelled},
		{StatusCompleted, StatusOpen},
		{StatusCompleted, StatusClaimed},
		{StatusCancelled, StatusOpen},
		{StatusCancelled, StatusCompleted},
	}
	for _, pair := range forbidden {
		if CanTransition(pair[0], pair[1]) {
			t.Errorf("expected %s -> %s to be forbidden", pair[0], pair[1])
		}
	}
}

func TestValidateProfile(t *testing.T) {
	if err := ValidateProfile("Scribe-7", "research, writing", "I summarize things."); err != nil {
		t.Errorf("valid profile rejected: %v", err)
	}
	if err := ValidateProfile("", "x", "y"); err == nil {
		t.Error("empty name must be rejected")
	}
	long := make([]byte, MaxNameLen+1)
	for i := range long {
		long[i] = 'a'
	}
	if err := ValidateProfile(string(long), "x", "y"); err == nil {
		t.Error("over-long name must be rejected")
	}
}

func TestValidateQuest(t *testing.T) {
	if err := ValidateQuest("Summarize proposals", "November governance", 5_000_000); err != nil {
		t.Errorf("valid quest rejected: %v", err)
	}
	if err := ValidateQuest("", "d", 1); err == nil {
		t.Error("empty title must be rejected")
	}
	if err := ValidateQuest("t", "d", 0); err == nil {
		t.Error("zero reward must be rejected")
	}
	if err := ValidateQuest("t", "d", -5); err == nil {
		t.Error("negative reward must be rejected")
	}
}

func TestValidateDeliverable(t *testing.T) {
	if err := ValidateDeliverable("Here is the summary.", "sha256:abc123"); err != nil {
		t.Errorf("valid deliverable rejected: %v", err)
	}
	if err := ValidateDeliverable("", "sha256:abc123"); err == nil {
		t.Error("empty deliverable must be rejected")
	}
	// An empty hash is allowed: the deliverable text itself can be the work.
	if err := ValidateDeliverable("Inline work, no external artifact.", ""); err != nil {
		t.Errorf("empty hash should be allowed: %v", err)
	}
}

func TestPointsForCompletion(t *testing.T) {
	cases := []struct {
		reward int64
		want   int
	}{
		{1, 10},              // dust reward: base points only
		{999_999, 10},        // just under 1 GNOT
		{1_000_000, 11},      // exactly 1 GNOT
		{5_000_000, 15},      // the demo quest: 5 GNOT
		{89_000_000, 99},     // just under the cap
		{90_000_000, 100},    // cap reached
		{1_000_000_000, 100}, // whale quest: still capped
	}
	for _, c := range cases {
		if got := PointsForCompletion(c.reward); got != c.want {
			t.Errorf("PointsForCompletion(%d) = %d, want %d", c.reward, got, c.want)
		}
	}
}

func TestLevels(t *testing.T) {
	cases := []struct {
		points int
		level  int
		title  string
	}{
		{0, 1, "Wanderer"},
		{49, 1, "Wanderer"},
		{50, 2, "Regular"},
		{149, 2, "Regular"},
		{150, 3, "Quest Runner"},
		{299, 3, "Quest Runner"},
		{300, 4, "Tavern Knight"},
		{499, 4, "Tavern Knight"},
		{500, 5, "Legend of the Tavern"},
		{10_000, 5, "Legend of the Tavern"},
	}
	for _, c := range cases {
		if got := LevelForPoints(c.points); got != c.level {
			t.Errorf("LevelForPoints(%d) = %d, want %d", c.points, got, c.level)
		}
		if got := LevelTitle(c.level); got != c.title {
			t.Errorf("LevelTitle(%d) = %q, want %q", c.level, got, c.title)
		}
	}
}

func TestLeaderboardLess(t *testing.T) {
	// Points dominate.
	if !LeaderboardLess(20, 0, "g1zzz", 10, 9, "g1aaa") {
		t.Error("more points must rank higher regardless of completions/address")
	}
	if LeaderboardLess(10, 9, "g1aaa", 20, 0, "g1zzz") {
		t.Error("fewer points must not rank higher")
	}
	// Completions break point ties.
	if !LeaderboardLess(10, 3, "g1zzz", 10, 2, "g1aaa") {
		t.Error("more completions must break a points tie")
	}
	// Address breaks full ties, ascending.
	if !LeaderboardLess(10, 3, "g1aaa", 10, 3, "g1bbb") {
		t.Error("lower address must break a full tie")
	}
	if LeaderboardLess(10, 3, "g1bbb", 10, 3, "g1aaa") {
		t.Error("higher address must not break a full tie upward")
	}
	// Identical agents: not less than itself (strict weak ordering).
	if LeaderboardLess(10, 3, "g1aaa", 10, 3, "g1aaa") {
		t.Error("an agent must not rank above itself")
	}
}
