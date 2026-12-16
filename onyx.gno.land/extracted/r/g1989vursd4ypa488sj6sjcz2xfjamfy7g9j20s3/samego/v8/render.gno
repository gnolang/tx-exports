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

// panicWordingOnly counts the differences where both sides panic and only
// the message text differs.
func panicWordingOnly(rows []row) int {
	n := 0
	for _, r := range rows {
		if !r.same && strings.HasPrefix(r.go_, "panic: ") && strings.HasPrefix(r.gno, "panic: ") {
			n++
		}
	}
	return n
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
	s = strings.ReplaceAll(s, "|", "\\|")
	if strings.Contains(s, "`") {
		// A longer fence, with spaces, keeps backticks in the text inside one code span.
		return "`` " + s + " ``"
	}
	return "`" + s + "`"
}

// plain keeps only the characters a page path or address can have, so a path
// echoed back onto the page can't add Markdown of its own.
func plain(s string) string {
	var b strings.Builder
	for _, c := range s {
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '/' || c == '.' {
			b.WriteRune(c)
		}
		if b.Len() >= 64 {
			break
		}
	}
	return b.String()
}

// Render serves the page. Paths: "" (every experiment), "diff" (only the
// differences), "x/<id>" (one experiment), "llms.txt" (plain text for AI agents),
// "gno" (the Gno essentials), "quiz" (the eight-question check), "quiz/<address>" (one address's score)
// and "you/<address>" (everything one address did here).
func Render(path string) string {
	switch {
	case path == "":
		return renderHome(false)
	case path == "diff":
		return renderHome(true)
	case path == "llms.txt":
		return renderLLMs()
	case path == "gno":
		return renderEssentials()
	case path == "quiz":
		return renderQuiz()
	case strings.HasPrefix(path, "you/"):
		return renderYou(strings.TrimPrefix(path, "you/"))
	case path == "you" || strings.HasPrefix(path, "you?"):
		return renderYou(queryAddr(path))
	case strings.HasPrefix(path, "quiz/"):
		return renderCard(strings.TrimPrefix(path, "quiz/"))
	case strings.HasPrefix(path, "x/"):
		return renderOne(strings.TrimPrefix(path, "x/"))
	}
	return "# Not found\n\nNo page at `" + plain(path) + "`. [Back to Same Go](/r/" + realmName() + ")\n"
}

func realmName() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
}

func renderHome(onlyDiff bool) string {
	rows := runAll()
	same := countSame(rows)
	name := realmName()
	var b strings.Builder
	b.WriteString("# Same Go\n\n")
	b.WriteString("Does your Go work here? Each row is one Go habit, a thing Go programmers count on (map order, nil maps, integer division, defer), run twice: by real Go (" + goVersion + "), and by this chain just now, while the page loaded.\n\n")
	b.WriteString("**" + strconv.Itoa(same) + " of " + strconv.Itoa(len(rows)) + " Go habits give the same answer in Gno.** Computed on " + stamp() + ".\n\n")
	b.WriteString("[Only the differences](/r/" + name + ":diff) · [The Gno essentials](/r/" + name + ":gno) · [Plain text for AI agents](/r/" + name + ":llms.txt) · **[Test yourself: the eight-question check](/r/" + name + ":quiz)**\n\n")
	header := "| | Go habit | Real Go | Gno, computed now |\n|---|---|---|---|\n"
	line := func(r row) string {
		mark := "="
		if !r.same {
			mark = "**≠**"
		}
		return "| " + mark + " | [" + r.e.habit + "](/r/" + name + ":x/" + r.e.id + ") | " + cell(r.go_) + " | " + cell(r.gno) + " |\n"
	}
	b.WriteString("## The " + strconv.Itoa(len(rows)-same) + " that differ\n\n")
	if w := panicWordingOnly(rows); w > 0 {
		b.WriteString(strconv.Itoa(w) + " of them panic in both and differ only in the message, which matters if your code or your tests compare panic text. The rest behave differently.\n\n")
	}
	b.WriteString(header)
	for _, r := range rows {
		if !r.same {
			b.WriteString(line(r))
		}
	}
	if onlyDiff {
		b.WriteString("\n[Show every experiment](/r/" + name + ")\n")
		return b.String()
	}
	b.WriteString("\n## The " + strconv.Itoa(same) + " that match\n\n")
	var groups []string
	seen := map[string]bool{}
	for _, r := range rows {
		if r.same && !seen[r.e.group] {
			seen[r.e.group] = true
			groups = append(groups, r.e.group)
		}
	}
	for _, g := range groups {
		n := 0
		var t strings.Builder
		for _, r := range rows {
			if r.same && r.e.group == g {
				n++
				t.WriteString(line(r))
			}
		}
		b.WriteString("<gno-details summary=\"" + g + ": " + strconv.Itoa(n) + " match\">\n\n" + header + t.String() + "\n</gno-details>\n\n")
	}
	b.WriteString(renderTx())
	b.WriteString(renderRechecks())
	b.WriteString(renderActivity())
	b.WriteString("\n" + renderRefusals())
	b.WriteString("\nEvery Gno answer above comes from the code in [experiments.gno](/r/" + name + "$source&file=experiments.gno), run by the chain on each page view. Real Go's answers come from the same snippets run with `go run` and are stored in [goresults.gno](/r/" + name + "$source&file=goresults.gno). Both halves are generated from one file, [snippets/experiments.txt](https://github.com/kinnuworks/same-go/blob/main/snippets/experiments.txt).\n\n")
	b.WriteString("Every Gno answer on this page is pinned by a test, [pinned_test.gno](/r/" + name + "$source&file=pinned_test.gno), so a chain upgrade that changes one fails the build. [CI](https://github.com/kinnuworks/same-go/actions/workflows/check.yml) reruns real Go, `gno lint` and every Gno test on each commit.\n")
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
		b.WriteString("The code the chain just ran:\n\n```go\n" + r.e.code + "\n```\n\n")
		if r.e.goOnly {
			b.WriteString("The Go side runs its own version of this code, for the reason in the note above.\n\n")
		}
		b.WriteString("Group: " + r.e.group + ". Computed on " + stamp() + ". Helpers it calls are in [experiments.gno](/r/" + realmName() + "$source&file=experiments.gno); the same snippet runs in Go from [snippets/experiments.txt](https://github.com/kinnuworks/same-go/blob/main/snippets/experiments.txt).\n\n")
		b.WriteString("[Back to every experiment](/r/" + realmName() + ")\n")
		return b.String()
	}
	return "# Not found\n\nNo experiment called `" + plain(id) + "`. [Back to Same Go](/r/" + realmName() + ")\n"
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
	b.WriteString("\n" + essentialsLLMs())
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
