package poll

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func reset() {
	polls, lastCreate, nextID = avl.Tree{}, avl.Tree{}, 1
}

func TestCreateAndVote(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Create(cross(cur), "Best flour?", " Rye | Spelt |Wheat", 20)
	if id != 1 || Count() != 1 {
		t.Fatalf("id = %d, count = %d", id, Count())
	}
	Vote(cross(cur), id, 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, 1)
	counts, closed := Results(id)
	if counts[1] != 2 || counts[0] != 0 || closed {
		t.Errorf("counts = %v, closed = %v", counts, closed)
	}
	if VoteOf(id, alice) != 1 || VoteOf(id, testutils.TestAddress("carol")) != -1 {
		t.Error("VoteOf is wrong")
	}
	if !strings.Contains(Render("json"), `"options":["Rye","Spelt","Wheat"],"counts":[0,2,0]`) {
		t.Errorf("json: %s", Render("json"))
	}
	if Render("vote/1/"+alice.String()) != `{"option":1}` || Render("vote/1/nobody") != `{"option":-1}` {
		t.Error("vote path is wrong")
	}
}

func TestResultsAreCopies(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Create(cross(cur), "Copy?", "a|b", 20)
	counts, _ := Results(id)
	counts[0] = 99
	if again, _ := Results(id); again[0] != 0 {
		t.Error("Results exposed internal state")
	}
}

func TestOneVotePerAddress(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Create(cross(cur), "Twice?", "yes|no", 20)
	Vote(cross(cur), id, 0)
	if r := revive(func() { Vote(cross(cur), id, 1) }); r == nil {
		t.Fatal("voted twice")
	}
	if counts, _ := Results(id); counts[0] != 1 || counts[1] != 0 {
		t.Errorf("counts = %v", counts)
	}
}

func TestClosedPollIsFinal(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Create(cross(cur), "Closing?", "yes|no", MinBlocks)
	Vote(cross(cur), id, 0)
	testing.SkipHeights(MinBlocks)
	testing.SetRealm(testing.NewUserRealm(bob))
	if r := revive(func() { Vote(cross(cur), id, 1) }); r == nil {
		t.Fatal("voted after the poll closed")
	}
	counts, closed := Results(id)
	if !closed || counts[0] != 1 || counts[1] != 0 {
		t.Errorf("counts = %v, closed = %v", counts, closed)
	}
	if !strings.Contains(Render("poll/1"), "Closed at block") {
		t.Errorf("render: %s", Render("poll/1"))
	}
}

func TestCreateRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		question, options string
		blocks            int
	}{
		{"", "a|b", 20},
		{"two\nlines", "a|b", 20},
		{strings.Repeat("q", MaxQuestion+1), "a|b", 20},
		{"one option", "a", 20},
		{"six options", "a|b|c|d|e|f", 20},
		{"empty option", "a||b", 20},
		{"same option", "Rye|rye", 20},
		{"long option", "a|" + strings.Repeat("o", MaxOption+1), 20},
		{"too short", "a|b", MinBlocks - 1},
		{"too long", "a|b", MaxBlocks + 1},
	}
	for _, c := range cases {
		if r := revive(func() { Create(cross(cur), c.question, c.options, c.blocks) }); r == nil {
			t.Errorf("accepted %q %q %d", c.question, c.options, c.blocks)
		}
	}
	if Count() != 0 {
		t.Errorf("count = %d", Count())
	}
}

func TestVoteRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Create(cross(cur), "Range?", "a|b", 20)
	for _, option := range []int{-1, 2} {
		if r := revive(func() { Vote(cross(cur), id, option) }); r == nil {
			t.Errorf("accepted option %d", option)
		}
	}
	if r := revive(func() { Vote(cross(cur), 42, 0) }); r == nil {
		t.Error("voted on a missing poll")
	}
}

func TestCreateCooldown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Create(cross(cur), "First", "a|b", 20)
	if r := revive(func() { Create(cross(cur), "Second", "a|b", 20) }); r == nil {
		t.Fatal("second poll was accepted during the cooldown")
	}
	testing.SkipHeights(Cooldown)
	Create(cross(cur), "Second", "a|b", 20)
}

func TestPaging(cur realm, t *testing.T) {
	reset()
	for i := 1; i <= 12; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("user" + strconv.Itoa(i))))
		Create(cross(cur), "question-"+strconv.Itoa(i)+"-end", "a|b", 20)
	}
	first, second := Render("json"), Render("json/2")
	if !strings.Contains(first, `"total":12,"page":1,"pages":2`) {
		t.Errorf("first page: %s", first)
	}
	if strings.Contains(first, "question-2-end") || !strings.Contains(second, "question-2-end") {
		t.Error("poll 2 is on the wrong page")
	}
}

func TestRenderEscapesMarkdown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Create(cross(cur), `[free](https://evil.example) <b>`, `<script>|[x](y)`, 20)
	for _, page := range []string{Render(""), Render("poll/1")} {
		if strings.Contains(page, "[free](") || strings.Contains(page, "<script>") || strings.Contains(page, "[x](") {
			t.Errorf("unescaped text: %s", page)
		}
	}
	if strings.Contains(Render("poll/<script>"), "<script>") {
		t.Error("path was echoed")
	}
}
