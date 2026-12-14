package shipmark2

import (
	"strings"
	"testing"
)

const hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const hashB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

func reset() {
	projects = map[string]*project{}
	order = nil
	total = 0
}

func TestRegisterAttestVerify(cur realm, t *testing.T) {
	reset()
	Register(cross(cur), "demo", "a demo project")
	Attest(cross(cur), "demo", "0.1.0", hashA, "first")
	Attest(cross(cur), "demo", "0.2.0", hashB, "second")
	if !Verify("demo", "0.1.0", hashA) {
		t.Fatal("correct hash must verify")
	}
	if Verify("demo", "0.1.0", hashB) {
		t.Fatal("wrong hash must not verify")
	}
	if Verify("demo", "9.9.9", hashA) || Verify("nope", "0.1.0", hashA) {
		t.Fatal("unknown project/version must not verify")
	}
	if Latest("demo") != "0.2.0 "+hashB {
		t.Fatalf("latest wrong: %q", Latest("demo"))
	}
	if ProjectCount() != 1 || AttestationCount() != 2 {
		t.Fatal("counters wrong")
	}
}

func TestYankKeepsRecordButRefusesVerify(cur realm, t *testing.T) {
	reset()
	Register(cross(cur), "demo", "")
	Attest(cross(cur), "demo", "1.0.0", hashA, "stable")
	Attest(cross(cur), "demo", "1.0.1", hashB, "hotfix")
	Yank(cross(cur), "demo", "1.0.1", "compromised build key")
	if Verify("demo", "1.0.1", hashB) {
		t.Fatal("yanked release must not verify")
	}
	if Latest("demo") != "1.0.0 "+hashA {
		t.Fatal("latest must fall back past yanked release")
	}
	page := Render("demo")
	if !strings.Contains(page, "YANKED: compromised build key") {
		t.Fatal("yanked record must stay visible with reason")
	}
}


func TestNameRules(t *testing.T) {
	for _, bad := range []string{"", "ab", "-abc", "abc-", "Abc", "a b", "a/b", "[x](http://evil)"} {
		if validName(bad) == "" {
			t.Fatalf("bad name accepted: %q", bad)
		}
	}
	for _, good := range []string{"abc", "my-project", "p2p-tool9"} {
		if validName(good) != "" {
			t.Fatalf("good name rejected: %q", good)
		}
	}
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset()
	Register(cross(cur), "demo", "[click](http://evil.example) <script>")
	Attest(cross(cur), "demo", "1.0.0", hashA, "[x](http://evil.example) | pipe")
	board := Render("")
	page := Render("demo")
	for _, out := range []string{board, page} {
		if strings.Contains(out, "[click](http://evil.example)") ||
			strings.Contains(out, "[x](http://evil.example)") ||
			strings.Contains(out, "<script>") {
			t.Fatalf("unescaped user text in render:\n%s", out)
		}
	}
	if !strings.Contains(page, "\\| pipe") {
		t.Fatal("pipe in note must be escaped so the table cannot break")
	}
}


// Note: panics across a cross-realm call cannot be recovered in gno test,
// so rejection paths (non-increasing version, non-owner attest) are
// exercised against the live realm and logged in BUILD-LOG.md instead.
func TestBoardRender(cur realm, t *testing.T) {
	reset()
	Register(cross(cur), "alpha", "first project")
	Register(cross(cur), "beta", "")
	Attest(cross(cur), "alpha", "2.0.0", hashA, "stable")
	board := Render("")
	for _, want := range []string{"2 projects", "1 attestations", "[alpha](:alpha)", "latest 2.0.0", "[beta](:beta)", "no releases yet"} {
		if !strings.Contains(board, want) {
			t.Fatalf("board missing %q:\n%s", want, board)
		}
	}
	if !strings.Contains(Render("ghost"), "Unknown project") {
		t.Fatal("unknown project page wrong")
	}
}
