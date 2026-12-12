package renderkit

import (
	"strings"
	"testing"
)

func TestTextEscapesMarkdownAndTags(t *testing.T) {
	got := Text("<gno-button href=\"x\" /> [link](y) *b*\nnext")
	for _, bad := range []string{"<gno", "](", "\n"} {
		if strings.Contains(got, bad) {
			t.Errorf("Text left %q in %q", bad, got)
		}
	}
}

func TestProgress(t *testing.T) {
	cases := map[string]string{
		Progress(0, 4):  "▱▱▱▱ 0/4",
		Progress(3, 4):  "▰▰▰▱ 3/4",
		Progress(9, 4):  "▰▰▰▰ 4/4",
		Progress(-1, 2): "▱▱ 0/2",
		Progress(1, 0):  "",
	}
	for got, want := range cases {
		if got != want {
			t.Errorf("got %q want %q", got, want)
		}
	}
}

func TestButtonAttributesCannotBreakOut(t *testing.T) {
	got := Button(`/x" onclick="y`, `a"><script>`, "tip")
	if strings.Count(got, `"`) != 6 {
		t.Errorf("quote injection: %s", got)
	}
	if strings.Contains(got, "<script") {
		t.Errorf("tag injection: %s", got)
	}
}

func TestColumnsAndCard(t *testing.T) {
	got := Columns(Card("a"), Card("b"))
	want := "<gno-columns>\n<gno-frame>\na\n</gno-frame>\n<gno-columns-sep>\n<gno-frame>\nb\n</gno-frame>\n</gno-columns>\n\n"
	if got != want {
		t.Errorf("got %q", got)
	}
	if Columns() != "" {
		t.Error("empty columns should render nothing")
	}
}

func TestCodeDefusesFences(t *testing.T) {
	got := Code("go", "a\n```\nb")
	if strings.Count(got, "```") != 2 {
		t.Errorf("inner fence not defused: %q", got)
	}
}

func TestTableEscapesPipes(t *testing.T) {
	got := Table([]string{"a", "b"}, [][]string{{"x|y", "z"}, {"only"}})
	if !strings.Contains(got, `x\|y`) {
		t.Errorf("pipe not escaped: %q", got)
	}
	if !strings.Contains(got, "| only |  |") {
		t.Errorf("short row not padded: %q", got)
	}
}
