package samego

import (
	"strconv"
	"strings"
	"testing"
)

// Every question has a known answer, and the eight cover all three kinds.
func TestEveryQuestionHasAnAnswer(t *testing.T) {
	kinds := map[string]int{}
	for _, id := range quizIDs {
		a, habit, detail, ok := lookup(id)
		if !ok || habit == "" || detail == "" {
			t.Errorf("question %q: answer %q, habit %q, detail %q", id, a, habit, detail)
		}
		kinds[a]++
	}
	for _, k := range []string{ansSame, ansDiffers, ansWontCompile} {
		if kinds[k] == 0 {
			t.Errorf("no question has the answer %q", k)
		}
	}
}

// The radio buttons read "won't compile", with the apostrophe, and each
// choice says what it means.
func TestQuizChoicesReadWell(t *testing.T) {
	out := renderQuiz()
	for _, want := range []string{
		`value="same" placeholder="Gno gives Go's answer"`,
		`value="differs" placeholder="Gno gives another answer"`,
		`value="won't compile" placeholder="Gno's compiler rejects it"`,
	} {
		if strings.Count(out, want) != len(quizIDs) {
			t.Errorf("quiz form should have %q once per question", want)
		}
	}
	if strings.Contains(out, `value="wont-compile"`) {
		t.Errorf("quiz form still offers the value wont-compile")
	}
}

// Both spellings count, so gnokey users can type the one without a quote.
func TestAnswerSpellings(t *testing.T) {
	for in, want := range map[string]string{
		"same": ansSame, " Same ": ansSame, "differs": ansDiffers,
		"won't compile": ansWontCompile, "wont-compile": ansWontCompile, "Won't Compile": ansWontCompile,
	} {
		got, ok := normalize(in)
		if !ok || got != want {
			t.Errorf("normalize(%q) = %q, %v; want %q", in, got, ok, want)
		}
	}
	for _, bad := range []string{"", "maybe", "wont compile?"} {
		if _, ok := normalize(bad); ok {
			t.Errorf("normalize(%q) accepted a bad answer", bad)
		}
	}
}

// The board keeps the best ten, highest score first, and the earlier block
// wins a tie.
func TestBoardKeepsTheBestTen(t *testing.T) {
	saved := board
	board = nil
	defer func() { board = saved }()
	for i := 0; i < 12; i++ {
		place(&score{addr: "a" + strconv.Itoa(i), right: i % 9, height: int64(100 - i)})
	}
	if len(board) != boardSize {
		t.Fatalf("board has %d entries, want %d", len(board), boardSize)
	}
	for i := 1; i < len(board); i++ {
		if better(board[i], board[i-1]) {
			t.Errorf("board[%d] (%s, %d right) should be above board[%d] (%s, %d right)", i, board[i].addr, board[i].right, i-1, board[i-1].addr, board[i-1].right)
		}
	}
	if board[0].right != 8 {
		t.Errorf("top score is %d, want 8", board[0].right)
	}
	// Re-placing an address moves it rather than adding it twice.
	s := board[len(board)-1]
	s.right = 9
	place(s)
	if board[0] != s || len(board) != boardSize {
		t.Errorf("improved score should move to the top once")
	}
}

func TestTieGoesToTheEarlierBlock(t *testing.T) {
	early := &score{right: 5, height: 10}
	late := &score{right: 5, height: 20}
	if !better(early, late) || better(late, early) {
		t.Errorf("a tie should go to the earlier block")
	}
	if !better(&score{right: 6, height: 99}, early) {
		t.Errorf("a higher score should win whatever the block")
	}
}

func TestSmallHelpers(t *testing.T) {
	if plural(1, "try", "tries") != "1 try" || plural(3, "try", "tries") != "3 tries" || plural(0, "try", "tries") != "0 tries" {
		t.Errorf("plural is wrong")
	}
	if short("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0") != "g1dmt3sa…3xc0" || short("g1abc") != "g1abc" {
		t.Errorf("short is wrong")
	}
	if answerText(ansWontCompile) != "won't compile" || answerText(ansSame) != "same" {
		t.Errorf("answerText is wrong")
	}
}

// A path can't inject Markdown or links into the "you" page.
func TestYouPageRejectsNonAddresses(t *testing.T) {
	out := Render("you/[x](http://evil)")
	if !strings.Contains(out, "# Not an address") || strings.Contains(out, "](http://evil)") {
		t.Errorf("you page echoed a bad path: %s", out)
	}
}

// The address form's value arrives URL-encoded: a pasted space comes as "+"
// or "%20" and must not make a real address fail.
func TestYouFormValueIsDecoded(t *testing.T) {
	const a = "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"
	for _, path := range []string{"you?addr=" + a, "you?addr=+" + a + "+", "you?addr=%20" + a, "you?x=1&addr=" + a} {
		if got := queryAddr(path); got != a {
			t.Errorf("queryAddr(%q) = %q, want %q", path, got, a)
		}
	}
	if got := queryAddr("you?addr=%3Cb%3E"); got != "<b>" {
		t.Errorf("queryAddr should decode %%3C, got %q", got)
	}
}

// The bare form page shows the form, not an empty "isn't an address" line.
func TestYouPageWithoutAnAddress(t *testing.T) {
	out := Render("you")
	if strings.Contains(out, "``") || !strings.Contains(out, `<gno-form path="you">`) {
		t.Errorf("bare you page: %s", out)
	}
	none := Render("you/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	if !strings.Contains(none, `<gno-form path="you">`) {
		t.Errorf("the nothing-yet page should offer the form too")
	}
}
