package samego

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// The challenge: eight Go habits, and for each one you say what Gno does with
// it. The right answers aren't stored anywhere: they are computed when you
// answer, by running the same experiments the main page runs.

const (
	ansSame        = "same"
	ansDiffers     = "differs"
	ansWontCompile = "wont-compile"
)

// quizIDs are experiment ids (from experiments.gno) and refusal ids (from
// compileresults.gno), in the order the questions appear.
var quizIDs = []string{"loop-var-capture", "map-order", "min-max", "seeded-rand", "time-now-twice", "goroutine", "time-zone", "fmt-import"}

type score struct {
	addr   string
	right  int
	wrong  []string // question ids answered wrong, on the best try
	tries  int
	height int64 // block of the best try
}

var (
	scores    avl.Tree // address -> *score, keeping each address's best try
	quizTries int
)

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

// Quiz scores your eight answers. Each answer is "same", "differs" or
// "wont-compile". Your best score is kept, with your address, on the
// leaderboard.
func Quiz(cur realm, q1, q2, q3, q4, q5, q6, q7, q8 string) string {
	answers := []string{q1, q2, q3, q4, q5, q6, q7, q8}
	addr := cur.Previous().Address().String()
	right := 0
	var wrong []string
	for i, id := range quizIDs {
		a := strings.TrimSpace(answers[i])
		if a != ansSame && a != ansDiffers && a != ansWontCompile {
			panic("question " + strconv.Itoa(i+1) + ": answer same, differs or wont-compile, not " + strconv.Quote(a))
		}
		if t, _, _ := truth(id); a == t {
			right++
		} else {
			wrong = append(wrong, id)
		}
	}
	quizTries++
	s := &score{addr: addr}
	if scores.Has(addr) {
		s = scores.Get(addr).(*score)
	}
	s.tries++
	if s.tries == 1 || right > s.right {
		s.right, s.wrong, s.height = right, wrong, runtime.ChainHeight()
	}
	scores.Set(addr, s)
	return "You got " + strconv.Itoa(right) + " of " + strconv.Itoa(len(quizIDs)) + ". Your card: /r/" + realmName() + ":quiz/" + addr
}

// leaders returns the best scores, highest first; ties go to the earlier block.
func leaders(n int) []*score {
	var all []*score
	scores.Iterate("", "", func(_ string, v any) bool {
		s := v.(*score)
		i := len(all)
		all = append(all, s)
		for i > 0 && better(s, all[i-1]) {
			all[i] = all[i-1]
			i--
		}
		all[i] = s
		return false
	})
	if len(all) > n {
		all = all[:n]
	}
	return all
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
	b.WriteString("Nothing here is an answer key: when you send your answers, the chain runs the same experiments as the [main page](/r/" + realmName() + ") and scores you against what it gets. Your best score goes on the board with your address.\n\n")
	b.WriteString("<gno-form exec=\"Quiz\">\n")
	for i, id := range quizIDs {
		_, habit, _ := truth(id)
		q := "q" + strconv.Itoa(i+1)
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"same\" description=\"" + strconv.Itoa(i+1) + ". " + habit + "\" />\n")
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"differs\" />\n")
		b.WriteString("  <gno-input name=\"" + q + "\" type=\"radio\" value=\"wont-compile\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	b.WriteString(renderBoard())
	return b.String()
}

func renderBoard() string {
	top := leaders(10)
	var b strings.Builder
	b.WriteString("## Board\n\n")
	if len(top) == 0 {
		b.WriteString("Nobody has answered yet. The first score sets the bar.\n")
		return b.String()
	}
	b.WriteString(strconv.Itoa(scores.Size()) + " addresses have answered, " + strconv.Itoa(quizTries) + " tries in all.\n\n")
	b.WriteString("| # | Address | Best score | Tries |\n|---|---|---|---|\n")
	for i, s := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + short(s.addr) + "](/r/" + realmName() + ":quiz/" + s.addr + ") | " + strconv.Itoa(s.right) + " of " + strconv.Itoa(len(quizIDs)) + " | " + strconv.Itoa(s.tries) + " |\n")
	}
	return b.String()
}

func renderCard(addr string) string {
	if !scores.Has(addr) {
		return "# No score yet\n\n`" + addr + "` hasn't taken the [eight-question check](/r/" + realmName() + ":quiz) yet.\n"
	}
	s := scores.Get(addr).(*score)
	var b strings.Builder
	b.WriteString("# " + strconv.Itoa(s.right) + " of " + strconv.Itoa(len(quizIDs)) + " on the Same Go check\n\n")
	b.WriteString("`" + s.addr + "`, best of " + strconv.Itoa(s.tries) + " tries, at block " + strconv.FormatInt(s.height, 10) + ".\n\n")
	if len(s.wrong) == 0 {
		b.WriteString("Every answer right.\n\n")
	} else {
		b.WriteString("| Missed | What Gno does, computed now |\n|---|---|\n")
		for _, id := range s.wrong {
			t, habit, detail := truth(id)
			b.WriteString("| " + habit + " | **" + strings.ReplaceAll(t, "-", " ") + "**: " + cell(detail) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Take the check](/r/" + realmName() + ":quiz) · [Every experiment](/r/" + realmName() + ")\n")
	return b.String()
}

func short(addr string) string {
	if len(addr) < 14 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
