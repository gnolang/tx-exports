package samego

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// The challenge: eight Go habits, and for each one you say what Gno does with
// it. Gno's half of each answer is computed when you answer, by running the
// same experiments the main page runs; Go's answers and the compiler errors
// were recorded by ./check.sh and are stored in goresults.gno and
// compileresults.gno.

const (
	ansSame        = "same"
	ansDiffers     = "differs"
	ansWontCompile = "wont-compile"
)

// quizIDs are experiment ids (from experiments.gno) and refusal ids (from
// compileresults.gno), in the order the questions appear.
var quizIDs = []string{"loop-var-capture", "map-order", "min-max", "int8-overflow", "time-now-twice", "goroutine", "time-zone", "fmt-import"}

type score struct {
	addr   string
	right  int
	wrong  []string // question ids answered wrong, on the best try
	said   []string // what was answered for each of them
	tries  int
	height int64 // block of the best try
}

var (
	scores    avl.Tree // address -> *score, keeping each address's best try
	board     []*score // the best ten, kept in order as scores come in
	quizTries int
)

const boardSize = 10

// truth runs the question's experiment now and says what Gno does with it.
func truth(id string) (string, string, string) {
	answer, habit, detail, ok := lookup(id)
	if !ok {
		panic("quiz question " + id + " is neither an experiment nor a refusal")
	}
	return answer, habit, detail
}

// lookup finds the question among the refusals and the experiments. A function
// that ends in panic, with results, never gets a verdict from the network's
// package approval oracle, so the panic lives in truth, inside an if.
func lookup(id string) (answer, habit, detail string, ok bool) {
	for _, r := range refusals {
		if r.id == id {
			return ansWontCompile, r.habit, "gno lint: " + r.gnoError, true
		}
	}
	for _, e := range experiments {
		if e.id != id {
			continue
		}
		g := e.run()
		want := goResults[e.id]
		if g == want {
			return ansSame, e.habit, "Go and Gno both give " + want, true
		}
		return ansDiffers, e.habit, "Go gives " + want + "; Gno gives " + g, true
	}
	return "", "", "", false
}

// normalize reads one answer. The form sends "won't compile"; from gnokey,
// "wont-compile" saves quoting the apostrophe. Case and spaces don't matter.
func normalize(a string) (string, bool) {
	switch strings.ToLower(strings.TrimSpace(a)) {
	case ansSame:
		return ansSame, true
	case ansDiffers:
		return ansDiffers, true
	case "won't compile", ansWontCompile:
		return ansWontCompile, true
	}
	return "", false
}

// Quiz scores your eight answers. Each answer is "same", "differs" or
// "won't compile" ("wont-compile" also works). Your best score is kept, with your address, on the
// leaderboard.
func Quiz(cur realm, q1, q2, q3, q4, q5, q6, q7, q8 string) string {
	answers := []string{q1, q2, q3, q4, q5, q6, q7, q8}
	addr := cur.Previous().Address().String()
	right := 0
	var wrong, said []string
	for i, id := range quizIDs {
		a, ok := normalize(answers[i])
		if !ok {
			panic("question " + strconv.Itoa(i+1) + ": answer same, differs or won't compile, not " + strconv.Quote(answers[i]))
		}
		if t, _, _ := truth(id); a == t {
			right++
		} else {
			wrong = append(wrong, id)
			said = append(said, a)
		}
	}
	quizTries++
	s := &score{addr: addr}
	if scores.Has(addr) {
		s = scores.Get(addr).(*score)
	}
	s.tries++
	if s.tries == 1 || right > s.right {
		s.right, s.wrong, s.said, s.height = right, wrong, said, runtime.ChainHeight()
	}
	scores.Set(addr, s)
	place(s)
	record(kindQuiz, false)
	return "You got " + strconv.Itoa(right) + " of " + strconv.Itoa(len(quizIDs)) + ". Your card: /r/" + realmName() + ":quiz/" + addr
}

// place moves s to its spot on the board, so rendering the board never has
// to sort every score.
func place(s *score) {
	for i, t := range board {
		if t.addr == s.addr {
			board = append(board[:i], board[i+1:]...)
			break
		}
	}
	i := len(board)
	for i > 0 && better(s, board[i-1]) {
		i--
	}
	if i >= boardSize {
		return
	}
	board = append(board, nil)
	copy(board[i+1:], board[i:])
	board[i] = s
	if len(board) > boardSize {
		board = board[:boardSize]
	}
}

func better(a, b *score) bool {
	if a.right != b.right {
		return a.right > b.right
	}
	return a.height < b.height
}

func renderQuiz() string {
	var b strings.Builder
	b.WriteString("# Same Go: the eight-question check\n\n")
	b.WriteString("For each Go habit, say what Gno does with it: gives the **same** answer as Go, gives a **different** one, or **won't compile**. ")
	b.WriteString("When you send your answers, the chain runs Gno's half of each experiment again, as the [main page](/r/" + realmName() + ") does, and compares it with real Go's recorded answer. Your best score goes on the board with your address.\n\n")
	b.WriteString("<gno-form exec=\"Quiz\">\n")
	for i, id := range quizIDs {
		_, habit, _ := truth(id)
		q := "q" + strconv.Itoa(i+1)
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"same\" placeholder=\"Gno gives Go's answer\" description=\"" + strconv.Itoa(i+1) + ". " + habit + "\" />\n")
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"differs\" placeholder=\"Gno gives another answer\" />\n")
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"won't compile\" placeholder=\"Gno's compiler rejects it\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	b.WriteString(renderBoard())
	return b.String()
}

func renderBoard() string {
	top := board
	var b strings.Builder
	b.WriteString("## Board\n\n")
	if len(top) == 0 {
		b.WriteString("Nobody has answered yet. The first score sets the bar.\n")
		return b.String()
	}
	b.WriteString(plural(scores.Size(), "address has", "addresses have") + " answered, " + plural(quizTries, "try", "tries") + " in all.\n\n")
	b.WriteString("| # | Address | Best score | Tries |\n|---|---|---|---|\n")
	for i, s := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + short(s.addr) + "](/r/" + realmName() + ":quiz/" + s.addr + ") | " + strconv.Itoa(s.right) + " of " + strconv.Itoa(len(quizIDs)) + " | " + strconv.Itoa(s.tries) + " |\n")
	}
	return b.String()
}

func renderCard(addr string) string {
	if !address(addr).IsValid() {
		return "# Not an address\n\n`" + plain(addr) + "` isn't a Gno address. [Take the eight-question check](/r/" + realmName() + ":quiz).\n"
	}
	if !scores.Has(addr) {
		return "# No score yet\n\n`" + addr + "` hasn't taken the [eight-question check](/r/" + realmName() + ":quiz) yet.\n"
	}
	s := scores.Get(addr).(*score)
	var b strings.Builder
	b.WriteString("# " + strconv.Itoa(s.right) + " of " + strconv.Itoa(len(quizIDs)) + " on the Same Go check\n\n")
	b.WriteString("`" + s.addr + "`, best of " + plural(s.tries, "try", "tries") + ", at block " + strconv.FormatInt(s.height, 10) + ".\n\n")
	if len(s.wrong) == 0 {
		b.WriteString("Every answer right.\n\n")
	} else {
		b.WriteString("| Missed | You said | What Gno does, computed now |\n|---|---|---|\n")
		for i, id := range s.wrong {
			t, habit, detail := truth(id)
			b.WriteString("| " + habit + " | " + answerText(s.said[i]) + " | **" + answerText(t) + "**: " + cell(detail) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Take the check](/r/" + realmName() + ":quiz) · [Every experiment](/r/" + realmName() + ")\n")
	return b.String()
}

func answerText(a string) string {
	if a == ansWontCompile {
		return "won't compile"
	}
	return a
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func short(addr string) string {
	if len(addr) < 14 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
