package tavernpoll

import (
	"strings"
	"testing"

	"gno.land/p/nt/urequire/v0"
)

func TestCreatePoll(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	testing.SetOriginCaller(creator)

	msg := CreatePoll(cross(cur), "Best drink?", "Ale,Mead,Wine")
	if !strings.Contains(msg, "0") {
		t.Fatalf("expected create message to contain poll id 0, got %q", msg)
	}
	if PollCount() != 1 {
		t.Fatalf("expected poll count 1, got %d", PollCount())
	}
	if TitleOf(0) != "Best drink?" {
		t.Fatalf("expected title %q, got %q", "Best drink?", TitleOf(0))
	}
	if OptionsOf(0) != "Ale,Mead,Wine" {
		t.Fatalf("expected options %q, got %q", "Ale,Mead,Wine", OptionsOf(0))
	}
	if IsClosed(0) {
		t.Fatalf("expected poll 0 to be open")
	}
}

func TestCreatePollValidation(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	testing.SetOriginCaller(creator)

	urequire.AbortsContains(t, cur, "title must not be empty", func() {
		CreatePoll(cross(cur), "", "Ale,Mead")
	})
	urequire.AbortsContains(t, cur, "poll requires 2 to 6 non-empty options", func() {
		CreatePoll(cross(cur), "Only one option", "Ale")
	})
	urequire.AbortsContains(t, cur, "poll requires 2 to 6 non-empty options", func() {
		CreatePoll(cross(cur), "Too many options", "A,B,C,D,E,F,G")
	})
}

func TestVoteAndChange(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	voter1 := address("g1voter100000000000000000000000000000")
	voter2 := address("g1voter200000000000000000000000000000")

	testing.SetOriginCaller(creator)
	CreatePoll(cross(cur), "Best drink?", "Ale,Mead,Wine")

	testing.SetOriginCaller(voter1)
	Vote(cross(cur), 0, 0)

	if TallyOf(0, 0) != 1 {
		t.Fatalf("expected tally for option 0 to be 1, got %d", TallyOf(0, 0))
	}
	if VoteOf(0, voter1) != 0 {
		t.Fatalf("expected voter1 vote to be 0, got %d", VoteOf(0, voter1))
	}

	Vote(cross(cur), 0, 1)

	if TallyOf(0, 0) != 0 {
		t.Fatalf("expected tally for option 0 to be 0, got %d", TallyOf(0, 0))
	}
	if TallyOf(0, 1) != 1 {
		t.Fatalf("expected tally for option 1 to be 1, got %d", TallyOf(0, 1))
	}
	if VoteOf(0, voter1) != 1 {
		t.Fatalf("expected voter1 vote to be 1, got %d", VoteOf(0, voter1))
	}

	Vote(cross(cur), 0, 1)

	if TallyOf(0, 0) != 0 {
		t.Fatalf("expected tally for option 0 to remain 0, got %d", TallyOf(0, 0))
	}
	if TallyOf(0, 1) != 1 {
		t.Fatalf("expected tally for option 1 to remain 1, got %d", TallyOf(0, 1))
	}

	testing.SetOriginCaller(voter2)
	Vote(cross(cur), 0, 1)

	if TallyOf(0, 1) != 2 {
		t.Fatalf("expected tally for option 1 to be 2, got %d", TallyOf(0, 1))
	}
	if VoteOf(0, voter2) != 1 {
		t.Fatalf("expected voter2 vote to be 1, got %d", VoteOf(0, voter2))
	}
}

func TestVoteInvalid(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	voter1 := address("g1voter100000000000000000000000000000")

	testing.SetOriginCaller(voter1)
	urequire.AbortsContains(t, cur, "poll not found", func() {
		Vote(cross(cur), 99, 0)
	})

	testing.SetOriginCaller(creator)
	CreatePoll(cross(cur), "Best drink?", "Ale,Mead,Wine")

	testing.SetOriginCaller(voter1)
	urequire.AbortsContains(t, cur, "option index out of range", func() {
		Vote(cross(cur), 0, 3)
	})
	urequire.AbortsContains(t, cur, "option index out of range", func() {
		Vote(cross(cur), 0, -1)
	})
}

func TestClosePoll(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	voter1 := address("g1voter100000000000000000000000000000")

	testing.SetOriginCaller(creator)
	CreatePoll(cross(cur), "Best drink?", "Ale,Mead,Wine")

	testing.SetOriginCaller(voter1)
	urequire.AbortsContains(t, cur, "only the poll creator may close it", func() {
		ClosePoll(cross(cur), 0)
	})

	testing.SetOriginCaller(creator)
	ClosePoll(cross(cur), 0)

	if !IsClosed(0) {
		t.Fatalf("expected poll 0 to be closed")
	}

	testing.SetOriginCaller(voter1)
	urequire.AbortsContains(t, cur, "poll is closed", func() {
		Vote(cross(cur), 0, 0)
	})

	testing.SetOriginCaller(creator)
	urequire.AbortsContains(t, cur, "poll is already closed", func() {
		ClosePoll(cross(cur), 0)
	})
}

func TestRender(cur realm, t *testing.T) {
	polls = nil

	creator := address("g1creator000000000000000000000000000")
	testing.SetOriginCaller(creator)
	CreatePoll(cross(cur), "Best drink?", "Ale,Mead,Wine")

	index := Render("")
	if !strings.Contains(index, "# TavernPoll") {
		t.Fatalf("expected index render to contain %q, got %q", "# TavernPoll", index)
	}
	if !strings.Contains(index, "Best drink?") {
		t.Fatalf("expected index render to contain poll title, got %q", index)
	}

	pollPage := Render("poll/0")
	if !strings.Contains(pollPage, "Best drink?") {
		t.Fatalf("expected poll render to contain poll title, got %q", pollPage)
	}
	if !strings.Contains(pollPage, "votes") {
		t.Fatalf("expected poll render to contain %q, got %q", "votes", pollPage)
	}

	missingPoll := Render("poll/99")
	if !strings.Contains(missingPoll, "Not Found") {
		t.Fatalf("expected missing poll render to contain %q, got %q", "Not Found", missingPoll)
	}

	bogus := Render("bogus")
	if !strings.Contains(bogus, "Not Found") {
		t.Fatalf("expected bogus render to contain %q, got %q", "Not Found", bogus)
	}
}