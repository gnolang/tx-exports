package croftkit

import (
	"strings"
	"testing"
)

func TestParseValidGolden(t *testing.T) {
	src := `# Alice's Croftfile
title: Alice — Go dev, Lagos
theme: oak
widget: bio | Building tiny things on gno.land.
widget: links | GitHub=https://github.com/alice ; X=https://x.com/alice
widget: feed
widget: guestbook | max=200
widget: tipjar | amounts=1,5
`
	spec, err := Parse(src)
	if err != nil {
		t.Fatalf("expected valid croftfile, got err: %v", err)
	}
	if spec.Title != "Alice — Go dev, Lagos" {
		t.Fatalf("unexpected title: %q", spec.Title)
	}
	if spec.Theme != "oak" {
		t.Fatalf("unexpected theme: %q", spec.Theme)
	}
	if len(spec.Slots) != 5 {
		t.Fatalf("expected 5 slots, got %d", len(spec.Slots))
	}
	if spec.Slots[2].Kind != "feed" || spec.Slots[2].Cfg != "" {
		t.Fatalf("unexpected feed slot: %+v", spec.Slots[2])
	}
	if spec.Slots[4].Kind != "tipjar" || spec.Slots[4].Cfg != "amounts=1,5" {
		t.Fatalf("unexpected tipjar slot: %+v", spec.Slots[4])
	}
}

func TestParseFormatRoundTrip(t *testing.T) {
	cases := []Spec{
		{
			Title: "Alice — Go dev, Lagos",
			Theme: "ember",
			Slots: []Slot{
				{Kind: "bio", Cfg: "Hello world"},
				{Kind: "links", Cfg: "GitHub=https://github.com/alice"},
				{Kind: "feed", Cfg: ""},
			},
		},
		{
			Title: "",
			Theme: "moss",
			Slots: []Slot{
				{Kind: "nym-croft002.roll", Cfg: "d20"},
			},
		},
		{
			Title: "Unicode title 🔥 日本語",
			Theme: "oak",
			Slots: nil,
		},
	}

	for i, orig := range cases {
		formatted := Format(orig)
		parsed, err := Parse(formatted)
		if err != nil {
			t.Fatalf("case %d: round-trip parse failed: %v\nsrc:\n%s", i, err, formatted)
		}
		if parsed.Title != orig.Title || parsed.Theme != orig.Theme {
			t.Fatalf("case %d: mismatch header got=%+v want=%+v", i, parsed, orig)
		}
		if len(parsed.Slots) != len(orig.Slots) {
			t.Fatalf("case %d: slot len got=%d want=%d", i, len(parsed.Slots), len(orig.Slots))
		}
		for j := range orig.Slots {
			if parsed.Slots[j] != orig.Slots[j] {
				t.Fatalf("case %d slot %d: got=%+v want=%+v", i, j, parsed.Slots[j], orig.Slots[j])
			}
		}
		// Canonical formatting must also be stable on second pass.
		if Format(parsed) != formatted {
			t.Fatalf("case %d: Format not canonical:\n1st:\n%s\n2nd:\n%s", i, formatted, Format(parsed))
		}
	}
}

func TestParseBoundariesNAndNPlusOne(t *testing.T) {
	// 1. Whole file size: N vs N+1
	okPad := strings.Repeat("a", MaxFileBytes-len("# "))
	if _, err := Parse("# " + okPad); err != nil {
		t.Fatalf("expected %d-byte file to pass, got %v", MaxFileBytes, err)
	}
	if _, err := Parse("# " + okPad + "x"); err == nil {
		t.Fatalf("expected %d-byte file to fail", MaxFileBytes+1)
	}

	// 2. Title length (in runes, including multi-byte): N vs N+1
	okTitle := strings.Repeat("é", MaxTitleChars)
	if _, err := Parse("title: " + okTitle); err != nil {
		t.Fatalf("expected %d-rune title to pass, got %v", MaxTitleChars, err)
	}
	if _, err := Parse("title: " + okTitle + "é"); err == nil {
		t.Fatalf("expected %d-rune title to fail", MaxTitleChars+1)
	}

	// 3. Slots count: N vs N+1
	var sb strings.Builder
	for i := 0; i < MaxSlots; i++ {
		sb.WriteString("widget: feed\n")
	}
	if _, err := Parse(sb.String()); err != nil {
		t.Fatalf("expected %d slots to pass, got %v", MaxSlots, err)
	}
	sb.WriteString("widget: feed\n")
	if _, err := Parse(sb.String()); err == nil {
		t.Fatalf("expected %d slots to fail", MaxSlots+1)
	}

	// 4. Slot cfg bytes: N vs N+1
	okCfg := strings.Repeat("x", MaxSlotCfgBytes)
	if _, err := Parse("widget: bio | " + okCfg); err != nil {
		t.Fatalf("expected %d-byte cfg to pass, got %v", MaxSlotCfgBytes, err)
	}
	if _, err := Parse("widget: bio | " + okCfg + "x"); err == nil {
		t.Fatalf("expected %d-byte cfg to fail", MaxSlotCfgBytes+1)
	}
}

func TestParseRejectsInvalidInputs(t *testing.T) {
	cases := []struct {
		name string
		src  string
	}{
		{"missing colon", "title Alice"},
		{"unknown key", "author: Alice"},
		{"duplicate title", "title: A\ntitle: B"},
		{"duplicate theme", "theme: ember\ntheme: oak"},
		{"empty title", "title:   "},
		{"unknown theme", "theme: neon"},
		{"empty widget", "widget: "},
		{"uppercase widget kind", "widget: Bio | hi"},
		{"leading dot kind", "widget: .bad"},
		{"control char NUL", "title: Alice\x00Bob"},
		{"control char BEL", "title: Alice\x07Bob"},
		{"control char ESC", "widget: bio | \x1b[31mred"},
		{"bare CR", "title: Alice\rtheme: oak"},
		{"DEL char", "title: Alice\x7f"},
	}

	for _, tc := range cases {
		if _, err := Parse(tc.src); err == nil {
			t.Errorf("case %q: expected error, got nil", tc.name)
		}
	}
}

func TestParseCRLFNormalized(t *testing.T) {
	src := "title: Alice\r\ntheme: moss\r\nwidget: feed\r\n"
	spec, err := Parse(src)
	if err != nil {
		t.Fatalf("expected CRLF croftfile to parse, got %v", err)
	}
	if spec.Title != "Alice" || spec.Theme != "moss" || len(spec.Slots) != 1 {
		t.Fatalf("unexpected spec: %+v", spec)
	}
}
