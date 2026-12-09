package plumbline

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// ruleLines returns "RULE@line" for each issue so cases can be compared compactly.
func ruleLines(r Report) []string {
	var out []string
	for _, is := range r.Issues {
		out = append(out, is.Rule+"@"+itoa(is.Line)+":"+is.Severity.String())
	}
	return out
}

func joined(r Report) string { return strings.Join(ruleLines(r), " ") }

type lintCase struct {
	name string
	md   string
	want string // space separated RULE@line:severity, "" means no issues
}

func runCases(t *testing.T, cases []lintCase) {
	t.Helper()
	for _, c := range cases {
		got := joined(Lint(c.md, Options{}))
		if got != c.want {
			t.Errorf("%s: got [%s], want [%s]\nreport:\n%s", c.name, got, c.want, Lint(c.md, Options{}).String())
		}
	}
}

func TestCleanPagesProduceNoIssues(t *testing.T) {
	runCases(t, []lintCase{
		{"plain", "# Title\n\nHello world.\n\n## Part\n\ntext", ""},
		{"table", "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n", ""},
		{"table aligned", "| a | b |\n|:--|--:|\n| 1 | 2 |\n", ""},
		{"table without outer pipes", "a | b\n--|--\n1 | 2\n", ""},
		{"escaped pipe in cell", "| a | b |\n|---|---|\n| x \\| y | 2 |\n", ""},
		{"pipe in code span", "| a | b |\n|---|---|\n| `x|y` | 2 |\n", ""},
		{"fence", "text\n\n```go\nfunc f() { [x](javascript:y) <script> }\n```\n\nmore", ""},
		{"tilde fence", "~~~\n# not a heading\n~~~\n", ""},
		{"link", "see [the docs](https://docs.gno.land/) and [home](/r/gnoland/home)", ""},
		{"realm link with args", "[x](/r/team/app:users/alice?sort=asc#top) [y](/p/team/lib/v0$source)", ""},
		{"autolink", "mail <me@example.com> or <https://example.com/a>", ""},
		{"image", "![logo](https://example.com/a.png)", ""},
		{"svg data image", "![x](data:image/svg+xml;base64,AAAA)", ""},
		{"inline code hides syntax", "use `[x]()` or `<script>` in docs", ""},
		{"escaped bracket", "\\[not a link\\](javascript:x)", ""},
		{"comment", "text <!-- note --> more", ""},
		{"known alert", "> [!NOTE]\n> hello\n\n> [!warning] careful\n> x", ""},
		{"columns", "<gno-columns>\nleft\n<gno-columns-sep>\nright\n</gno-columns>\n", ""},
		{"columns uppercase tags", "<GNO-COLUMNS>\nleft\n<Gno-Columns-Sep/>\nright\n</Gno-Columns>\n", ""},
		{"gno tags known", "<gno-icon name=\"x\" />\n", ""},
		{"image inside link", "[![logo](https://example.com/a.png)](/r/team/app)", ""},
		{"nested parens in url", "[w](https://example.com/a_(b))", ""},
		{"link with title", "[w](https://example.com \"a title\")", ""},
		{"crlf", "# T\r\n\r\ntext\r\n", ""},
		{"bom at start", "\ufeff# T\n", ""},
		{"tab and newline controls", "a\tb\n\nc", ""},
	})
}

func TestRuleCases(t *testing.T) {
	runCases(t, []lintCase{
		{"PL001 unclosed fence", "a\n\n```go\ncode\n", "PL001@3:error"},
		{"PL001 shorter closer does not close", "````\ncode\n```\n", "PL001@1:error"},
		{"PL001 inside quote", "> ```\n> x\n", "PL001@1:error"},
		{"PL002 heading skip", "# A\n\n### B\n", "PL002@3:warning"},
		{"PL002 first heading may be deep", "## A\n\n### B\n", ""},
		{"PL003 two h1", "# A\n\n# B\n", "PL003@3:info"},
		{"hash without space is not heading", "#A\n\n###B\n", ""},
		{"PL004 empty destination", "[x]()", "PL004@1:error"},
		{"PL004 empty angle destination", "[x](<>)", "PL004@1:error"},
		{"PL004 empty text", "[](/r/a/b)", "PL004@1:warning"},
		{"PL004 empty image source", "![alt]()", "PL004@1:error"},
		{"PL005 javascript", "[x](javascript:alert(1))", "PL005@1:error"},
		{"PL005 mixed case and embedded tab", "[x](<JaVa\tScRiPt:alert(1)>)", "PL005@1:error"},
		{"PL005 leading space", "[x](< javascript:alert(1)>)", "PL005@1:error"},
		{"PL005 data link", "[x](data:text/html;base64,AAAA)", "PL005@1:error"},
		{"PL005 autolink", "<javascript:alert(1)>", "PL005@1:error"},
		{"PL005 image script", "![x](javascript:alert(1))", "PL005@1:error"},
		{"PL006 raster data image", "![x](data:image/png;base64,AAAA)", "PL006@1:error"},
		{"PL006 data scheme mixed case", "![x](DATA:image/png;base64,AAAA)", "PL006@1:error"},
		{"PL006 missing alt", "![](https://example.com/a.png)", "PL006@1:warning"},
		{"PL007 uppercase path", "[x](/r/Demo/Counter)", "PL007@1:warning"},
		{"PL007 space in path", "[x](</r/demo/my realm>)", "PL007@1:warning"},
		{"PL007 empty element", "[x](/r/demo//app)", "PL007@1:warning"},
		{"PL007 no namespace", "[x](/r/:path)", "PL007@1:warning"},
		{"PL007 trailing slash ok", "[x](/r/demo/app/)", ""},
		{"PL007 hyphen namespace ok", "[x](/r/my-team/app)", ""},
		{"PL008 header narrower than delimiter", "| a | b |\n|---|---|---|\n| 1 | 2 |\n", "PL008@1:error"},
		{"PL008 short row", "| a | b |\n|---|---|\n| 1 |\n", "PL008@3:warning"},
		{"PL008 long row", "| a | b |\n|---|---|\n| 1 | 2 | 3 |\n", "PL008@3:warning"},
		{"table ends at blank line", "| a | b |\n|---|---|\n| 1 | 2 |\n\n| 1 |\n", ""},
		{"setext underline is not a table", "text\n---\n", ""},
		{"PL008 indented code is not a table", "# A\n\n    code with | pipe\n    |---|---|---|\n", ""},
		{"PL008 indented continuation row still checked", "| a | b |\n|---|---|\n    | 1 |\n", "PL008@3:warning"},
		{"PL007 long query string is not counted", "[x](/r/demo/foo:bar?a=" + strings.Repeat("x", 300) + ")", ""},
		{"PL007 long path is counted", "[x](/r/demo/" + strings.Repeat("x", 300) + ")", "PL007@1:warning"},
		{"PL009 script", "hello <script>x</script>", "PL009@1:error"},
		{"PL009 iframe", "<iframe src=\"x\"></iframe>", "PL009@1:error"},
		{"PL009 event handler", "<a href=\"/x\" onclick=\"y()\">z</a>", "PL009@1:error"},
		{"PL009 plain html", "a <b>bold</b> word", "PL009@1:warning"},
		{"PL009 unknown gno tag", "<gno-bogus>", "PL009@1:warning"},
		{"PL009 text with less-than", "if a < b and 1<2 then", ""},
		{"PL010 legacy separator", "<gno-columns>\na\n|||\nb\n</gno-columns>\n", "PL010@3:warning"},
		{"PL010 unclosed columns", "<gno-columns>\na\n", "PL010@1:error"},
		{"PL010 close without open", "a\n</gno-columns>\n", "PL010@2:error"},
		{"PL010 separator outside", "<gno-columns-sep>\n", "PL010@1:warning"},
		{"PL010 columns tag inline", "x <gno-columns> y", "PL010@1:warning"},
		{"PL011 nesting five deep", strings.Repeat("<gno-columns>\n", 5) + "x\n" + strings.Repeat("</gno-columns>\n", 5), "PL011@5:warning"},
		{"PL011 four deep ok", strings.Repeat("<gno-columns>\n", 4) + "x\n" + strings.Repeat("</gno-columns>\n", 4), ""},
		{"PL012 bidi override", "ab\u202Ecd", "PL012@1:error"},
		{"PL012 zero width", "a\u200Bb", "PL012@1:warning"},
		{"PL012 nul", "a\x00b", "PL012@1:error"},
		{"PL012 control", "a\x07b", "PL012@1:warning"},
		{"PL014 empty", "", "PL014@0:warning"},
		{"PL014 blank", " \n\n ", "PL014@0:warning"},
		{"PL015 http link", "[x](http://example.com)", "PL015@1:info"},
		{"PL016 unknown alert", "> [!IMPORTANT]\n> x", "PL016@1:warning"},
		{"alert syntax in text is ignored", "[!NOTE] not quoted", ""},
	})
}

func TestSizeBudget(t *testing.T) {
	big := strings.Repeat("x", 120)
	r := Lint(big, Options{MaxBytes: 100})
	uassert.Equal(t, "PL013@0:warning", joined(r))
	r = Lint(big, Options{MaxBytes: 120})
	uassert.Equal(t, "", joined(r))
	r = Lint(big, Options{})
	uassert.Equal(t, "", joined(r))
	r = Lint(big, DefaultOptions())
	uassert.Equal(t, "", joined(r))
	r = Lint(strings.Repeat("a", DefaultMaxBytes+1), DefaultOptions())
	uassert.True(t, r.HasRule("PL013"))
}

func TestOptions(t *testing.T) {
	md := "[x](http://a.example)\n\n# A\n\n### B\n"
	uassert.Equal(t, "PL015@1:info PL002@5:warning", joined(Lint(md, Options{})))
	uassert.Equal(t, "PL002@5:warning", joined(Lint(md, Options{Disabled: []string{"PL015"}})))
	uassert.Equal(t, "PL002@5:warning", joined(Lint(md, Options{MinSeverity: Warning})))
	uassert.Equal(t, "", joined(Lint(md, Options{MinSeverity: Error})))
}

func TestIssuesAreOrderedByLine(t *testing.T) {
	md := "[x]()\n\n![](a.png)\n\nz\u202E\n"
	r := Lint(md, Options{})
	prev := -1
	for _, is := range r.Issues {
		if is.Line < prev {
			t.Fatalf("issues out of order: %s", r.String())
		}
		prev = is.Line
	}
	uassert.Equal(t, 3, len(r.Issues))
}

func TestReportHelpers(t *testing.T) {
	r := Lint("[x]()\n\n### a\n\n> [!IMPORTANT]\n> hi\n\n[y](http://z.example)\n", Options{})
	uassert.Equal(t, 1, r.Count(Error))
	uassert.Equal(t, 1, r.Count(Warning))
	uassert.Equal(t, 1, r.Count(Info))
	uassert.False(t, r.OK())
	uassert.False(t, r.Clean())
	uassert.Equal(t, "1 error, 1 warning, 1 info", r.Summary())
	uassert.True(t, r.HasRule("PL004"))
	uassert.False(t, r.HasRule("PL001"))
	uassert.Equal(t, 9, r.Lines)

	ok := Lint("# fine\n", Options{})
	uassert.True(t, ok.OK())
	uassert.True(t, ok.Clean())
	uassert.Equal(t, "no issues", ok.String())
	uassert.Equal(t, "0 errors, 0 warnings, 0 info", ok.Summary())
	uassert.Equal(t, "No issues found.\n", ok.Markdown())

	info := Lint("[y](http://z.example)", Options{})
	uassert.True(t, info.OK())
	uassert.True(t, info.Clean()) // info alone keeps a page clean
}

func TestStringFormat(t *testing.T) {
	r := Lint("a\n[x]()\n", Options{})
	uassert.Equal(t, "line 2: error PL004: link has an empty destination", r.String())
	r = Lint("", Options{})
	uassert.Equal(t, "document: warning PL014: the document is empty; gnoweb shows a blank page", r.String())
}

func TestMarkdownTableEscapesMessages(t *testing.T) {
	// The message quotes the link text, which could carry a pipe or markdown.
	r := Lint("[x](javascript:a|b)", Options{})
	md := r.Markdown()
	uassert.True(t, strings.HasPrefix(md, "| Line | Severity | Rule | Message |\n|---|---|---|---|\n| 1 | error | PL005 | "))
	// The result must itself be a well-formed table with four columns.
	check := Lint(md, Options{})
	uassert.False(t, check.HasRule("PL008"))
	rows := strings.Split(strings.TrimSpace(md), "\n")
	uassert.Equal(t, 3, len(rows))
	uassert.Equal(t, 4, countCells(rows[2]))
}

func TestRulesTable(t *testing.T) {
	rs := Rules()
	uassert.Equal(t, 16, len(rs))
	seen := map[string]bool{}
	for _, r := range rs {
		uassert.False(t, seen[r.ID], "duplicate "+r.ID)
		seen[r.ID] = true
		uassert.True(t, r.Title != "" && r.Why != "", "rule "+r.ID+" needs text")
	}
	rs[0].ID = "changed"
	r, ok := RuleByID("PL001")
	uassert.True(t, ok)
	uassert.Equal(t, "PL001", r.ID) // Rules returns a copy
	_, ok = RuleByID("PL999")
	uassert.False(t, ok)
}

// Every rule in the table is exercised by at least one lint case above.
func TestEveryRuleCanFire(t *testing.T) {
	samples := map[string]string{
		"PL001": "```\nx",
		"PL002": "# a\n### b",
		"PL003": "# a\n# b",
		"PL004": "[x]()",
		"PL005": "[x](javascript:y)",
		"PL006": "![x](data:image/png;base64,AA)",
		"PL007": "[x](/r/A/b)",
		"PL008": "| a |\n|--|--|",
		"PL009": "<script>",
		"PL010": "<gno-columns>",
		"PL011": strings.Repeat("<gno-frame>\n", 5),
		"PL012": "a\u202Eb",
		"PL013": strings.Repeat("a", 200),
		"PL014": "",
		"PL015": "[x](http://a.example)",
		"PL016": "> [!BOGUS]",
	}
	for _, r := range Rules() {
		md, ok := samples[r.ID]
		if !ok {
			t.Fatalf("no sample for %s", r.ID)
		}
		rep := Lint(md, Options{MaxBytes: 100})
		if !rep.HasRule(r.ID) {
			t.Errorf("%s did not fire on %q: %s", r.ID, md, rep.String())
		}
	}
}

// Malformed input must never panic and must stay fast.
func TestJunkInputDoesNotPanic(t *testing.T) {
	junk := []string{
		"[", "]", "](", "[](", "[x](", "[x](<", "[x](<a", "[x](a \"b", "[x](a (b", "![", "![](",
		"<", "</", "<a", "<a href=", "<!--", "<!-- x", "<gno-columns", "<gno-columns>>", "<<<>>>",
		"`", "``", "```", "`a", "``a`", "\\", "a\\", "|", "||", "|||", "| |\n|-|", "|\n|-|", ":-:|:-:", "a|b\n-|-",
		">", ">>>", "> [", "> [!", "> [!]", "> [!x", "#", "######", "#######", "\x00", "\r", "\r\r\n",
		"\u202e", "\ufeff", "\xff\xfe", "[x](\xff)", strings.Repeat("[", 2000), strings.Repeat("`", 999),
		strings.Repeat("(", 5000), strings.Repeat("<gno-frame>\n", 300), strings.Repeat("| a |\n", 400),
		strings.Repeat("[a](b)", 3000),
	}
	for _, j := range junk {
		_ = Lint(j, DefaultOptions())
		_ = Lint(j+"\n"+j, DefaultOptions())
	}
}

func TestGoldenHelpers(t *testing.T) {
	uassert.Equal(t, "", Diff("a\nb\n", "a\r\nb  \n\n"))
	uassert.Equal(t, "", Diff("", ""))
	uassert.Equal(t, "", Diff("", "\n\n"))
	d := Diff("a\nb\nc", "a\nB\nc")
	uassert.True(t, strings.Contains(d, "line 2"))
	uassert.True(t, strings.Contains(d, "want: \"b\""))
	uassert.True(t, strings.Contains(d, "got:  \"B\""))
	d = Diff("a\nb\nc", "a\nb")
	uassert.True(t, strings.Contains(d, "ends early at line 2"))
	uassert.True(t, strings.Contains(d, "want 3 lines, got 2"))
	d = Diff("a", "a\nb")
	uassert.True(t, strings.Contains(d, "extra text from line 2"))
}

// fakeT records failures so the helpers can be tested for failing as well as passing.
type fakeT struct {
	failures []string
}

func (f *fakeT) Helper() {}
func (f *fakeT) Errorf(format string, args ...any) {
	f.failures = append(f.failures, format)
}

func TestAssertHelpers(t *testing.T) {
	var ok fakeT
	uassert.True(t, AssertNoErrors(&ok, "# fine"))
	uassert.True(t, AssertClean(&ok, "# fine"))
	uassert.True(t, AssertGolden(&ok, "a\nb", "a\nb\n"))
	uassert.Equal(t, 0, len(ok.failures))

	var bad fakeT
	uassert.False(t, AssertNoErrors(&bad, "[x]()"))
	uassert.False(t, AssertClean(&bad, "# a\n### b"))
	uassert.False(t, AssertGolden(&bad, "a", "b"))
	uassert.Equal(t, 3, len(bad.failures))

	// warnings alone pass AssertNoErrors but fail AssertClean
	var mixed fakeT
	uassert.True(t, AssertNoErrors(&mixed, "# a\n### b"))
	uassert.Equal(t, 0, len(mixed.failures))

	// options are honoured
	var opt fakeT
	uassert.True(t, AssertClean(&opt, "# a\n### b", Options{Disabled: []string{"PL002"}}))
}

func TestDefaultOptionsAreUsedByHelpers(t *testing.T) {
	var f fakeT
	big := strings.Repeat("a", DefaultMaxBytes+10)
	uassert.False(t, AssertClean(&f, big))
	uassert.True(t, AssertClean(&f, big, Options{}))
}
