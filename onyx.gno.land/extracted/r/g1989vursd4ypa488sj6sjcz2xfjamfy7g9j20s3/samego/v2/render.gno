package samego

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type row struct {
	e    experiment
	gno  string
	go_  string
	same bool
}

// runAll runs every experiment now, on the chain, and pairs it with real Go's answer.
func runAll() []row {
	rows := make([]row, 0, len(experiments))
	for _, e := range experiments {
		g := e.run()
		want, ok := goResults[e.id]
		if !ok {
			panic("no Go result for " + e.id + ": run go/gen.py")
		}
		rows = append(rows, row{e: e, gno: g, go_: want, same: g == want})
	}
	return rows
}

func countSame(rows []row) int {
	n := 0
	for _, r := range rows {
		if r.same {
			n++
		}
	}
	return n
}

func stamp() string {
	return "chain " + runtime.ChainID() + ", block " + strconv.FormatInt(runtime.ChainHeight(), 10)
}

func cell(s string) string {
	return "`" + strings.ReplaceAll(s, "|", "\\|") + "`"
}

// Render serves the page. Paths: "" (every experiment), "diff" (only the
// differences), "x/<id>" (one experiment), "llms.txt" (plain text for AI agents),
// "quiz" (the eight-question check) and "quiz/<address>" (one address's score).
func Render(path string) string {
	switch {
	case path == "":
		return renderHome(false)
	case path == "diff":
		return renderHome(true)
	case path == "llms.txt":
		return renderLLMs()
	case path == "quiz":
		return renderQuiz()
	case strings.HasPrefix(path, "quiz/"):
		return renderCard(strings.TrimPrefix(path, "quiz/"))
	case strings.HasPrefix(path, "x/"):
		return renderOne(strings.TrimPrefix(path, "x/"))
	}
	return "# Not found\n\nNo page at `" + path + "`. [Back to Same Go](/r/" + realmName() + ")\n"
}

func realmName() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
}

func renderHome(onlyDiff bool) string {
	rows := runAll()
	same := countSame(rows)
	var b strings.Builder
	b.WriteString("# Same Go\n\n")
	b.WriteString("Does your Go work here? Each row is one Go habit, run twice: by real Go (" + goVersion + "), and by this chain just now, while the page loaded.\n\n")
	b.WriteString("**" + strconv.Itoa(same) + " of " + strconv.Itoa(len(rows)) + " Go habits give the same answer in Gno.** Computed on " + stamp() + ".\n\n")
	if onlyDiff {
		b.WriteString("Showing only the differences. [Show every experiment](/r/" + realmName() + ")\n\n")
	} else {
		b.WriteString("Differences first. [Only the differences](/r/" + realmName() + ":diff) · [Plain text for AI agents](/r/" + realmName() + ":llms.txt) · **[Test yourself: the eight-question check](/r/" + realmName() + ":quiz)**\n\n")
	}
	b.WriteString("| | Go habit | Real Go | Gno, computed now |\n|---|---|---|---|\n")
	for _, pass := range []bool{false, true} {
		for _, r := range rows {
			if r.same != pass || (onlyDiff && r.same) {
				continue
			}
			mark := "same"
			if !r.same {
				mark = "**differs**"
			}
			b.WriteString("| " + mark + " | [" + r.e.habit + "](/r/" + realmName() + ":x/" + r.e.id + ") | " + cell(r.go_) + " | " + cell(r.gno) + " |\n")
		}
	}
	b.WriteString("\n" + renderTx())
	b.WriteString("\n" + renderRefusals())
	b.WriteString("\nEvery Gno answer above comes from the code in [experiments.gno](/r/" + realmName() + "$source&file=experiments.gno), run by the chain on each page view. Real Go's answers come from the same snippets run with `go run` and are stored in [goresults.gno](/r/" + realmName() + "$source&file=goresults.gno).\n")
	return b.String()
}

func renderOne(id string) string {
	for _, r := range runAll() {
		if r.e.id != id {
			continue
		}
		var b strings.Builder
		b.WriteString("# " + r.e.habit + "\n\n")
		b.WriteString("| Real Go (" + goVersion + ") | Gno, computed now |\n|---|---|\n| " + cell(r.go_) + " | " + cell(r.gno) + " |\n\n")
		if r.same {
			b.WriteString("**Same answer.** Your Go habit works here.\n\n")
		} else {
			b.WriteString("**Different answer.**\n\n")
		}
		if r.e.note != "" {
			b.WriteString(r.e.note + "\n\n")
		}
		if r.e.goOnly {
			b.WriteString("The Go side runs its own version of this code, for the reason in the note above.\n\n")
		}
		b.WriteString("Group: " + r.e.group + ". Computed on " + stamp() + ". The code is the `" + r.e.id + "` entry in [experiments.gno](/r/" + realmName() + "$source&file=experiments.gno).\n\n")
		b.WriteString("[Back to every experiment](/r/" + realmName() + ")\n")
		return b.String()
	}
	return "# Not found\n\nNo experiment called `" + id + "`. [Back to Same Go](/r/" + realmName() + ")\n"
}

func renderLLMs() string {
	rows := runAll()
	var b strings.Builder
	b.WriteString("Same Go: Go habits checked on Gno (gno.land/r/" + realmName() + ")\n")
	b.WriteString("Real Go " + goVersion + " vs Gno on " + stamp() + ". " + strconv.Itoa(countSame(rows)) + " of " + strconv.Itoa(len(rows)) + " give the same answer.\n\n")
	for _, pass := range []bool{false, true} {
		for _, r := range rows {
			if r.same != pass {
				continue
			}
			v := "SAME"
			if !r.same {
				v = "DIFFERS"
			}
			b.WriteString("- [" + v + "] " + r.e.habit + ". Go: " + r.go_ + ". Gno: " + r.gno + ".")
			if r.e.note != "" {
				b.WriteString(" " + r.e.note)
			}
			b.WriteString("\n")
		}
	}
	b.WriteString("\n" + txLLMs())
	b.WriteString("\nGo that Gno's compiler rejects (exact gno lint error, then what to write instead):\n")
	for _, r := range refusals {
		b.WriteString("- " + r.habit + ". Gno: " + r.gnoError + ". Instead: " + r.instead + "\n")
	}
	return b.String()
}

func renderRefusals() string {
	var b strings.Builder
	b.WriteString("## Go that won't compile here\n\n")
	b.WriteString("Real Go compiles each of these. Gno's compiler rejects them; the error is the exact text `gno lint` printed. The snippets are in the project's compilecheck folder, and its checks rerun both compilers.\n\n")
	b.WriteString("| Go habit | Gno's compiler says | Write this instead |\n|---|---|---|\n")
	for _, r := range refusals {
		b.WriteString("| " + r.habit + " | " + cell(r.gnoError) + " | " + r.instead + " |\n")
	}
	return b.String()
}
