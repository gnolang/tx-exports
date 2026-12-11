package notice

import "testing"

func TestCheck(t *testing.T) {
	cases := []struct {
		name               string
		kind               Kind
		title, body, link  string
		wantOK             bool
	}{
		{"ok", Action, "Round 3 is due", "", "/r/foo/arisan:c/1", true},
		{"ok action link", Action, "Reveal", "", ActionLink("gno.land/r/foo/duel", "Reveal", "id", "7"), true},
		{"bad kind", Kind("spam"), "x", "", "", false},
		{"empty title", Info, "   ", "", "", false},
		{"long title", Info, string(make([]byte, MaxTitleLen+1)), "", "", false},
		{"external link", Info, "x", "", "https://evil.example", false},
		{"protocol relative", Info, "x", "", "/r//evil.example", false},
		{"traversal", Info, "x", "", "/r/foo/../bar", false},
		{"markdown break", Info, "x", "", "/r/foo)[x](https://evil", false},
		{"control char", Info, "a\x07b", "", "", false},
	}
	for _, c := range cases {
		got := Check(c.kind, c.title, c.body, c.link)
		if (got == "") != c.wantOK {
			t.Errorf("%s: Check()=%q, wantOK=%v", c.name, got, c.wantOK)
		}
	}
}

func TestActionLink(t *testing.T) {
	got := ActionLink("gno.land/r/foo/arisan", "Pay", "circle", "1", "round", "3")
	want := "/r/foo/arisan$help&func=Pay&circle=1&round=3"
	if got != want {
		t.Errorf("got %q want %q", got, want)
	}
}

func TestEscapeMarkdown(t *testing.T) {
	got := EscapeMarkdown("[click](https://x) <gno-button/>\n# h")
	want := `\[click\]\(https://x\) \<gno\-button/\> \# h`
	if got != want {
		t.Errorf("got %q want %q", got, want)
	}
}
