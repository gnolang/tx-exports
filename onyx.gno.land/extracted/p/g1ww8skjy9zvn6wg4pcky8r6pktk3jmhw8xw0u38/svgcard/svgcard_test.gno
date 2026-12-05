package svgcard

import (
	"strings"
	"testing"
)

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{-10, "0 GNOT"},
		{1000000, "1 GNOT"},
		{1500000, "1.5 GNOT"},
		{250000, "0.25 GNOT"},
		{5000, "0.005 GNOT"},
		{12345678, "12.345678 GNOT"},
	}
	for _, tc := range cases {
		got := FormatGNOT(tc.in)
		if got != tc.want {
			t.Fatalf("FormatGNOT(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestEscapeXML(t *testing.T) {
	raw := `<script>alert("x&y")</script>`
	got := EscapeXML(raw)
	if strings.Contains(got, "<script>") {
		t.Fatalf("EscapeXML failed to escape script tag: %s", got)
	}
	if !strings.Contains(got, "&lt;script&gt;") || !strings.Contains(got, "&amp;") {
		t.Fatalf("unexpected EscapeXML output: %s", got)
	}
}

func TestRenderEditionCardDeterministic(t *testing.T) {
	opts := EditionCardOptions{
		TokenID:       7,
		Title:         "Why Gno Realms Change Consumer Publishing",
		AuthorHandle:  "reza",
		Slug:          "gno-publishing",
		Serial:        1,
		MaxSupply:     50,
		PriceUgnot:    2500000,
		CollectorAddr: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
		BlockHeight:   12345,
	}
	svg1 := RenderEditionCard(opts)
	svg2 := RenderEditionCard(opts)
	if svg1 != svg2 {
		t.Fatal("RenderEditionCard must be deterministic")
	}
	if !strings.HasPrefix(svg1, "<svg ") || !strings.HasSuffix(svg1, "</svg>") {
		t.Fatal("invalid SVG wrapper")
	}
	if !strings.Contains(svg1, "EDITION #1 / 50") {
		t.Fatalf("missing edition serial in SVG: %s", svg1)
	}
	if !strings.Contains(svg1, "2.5 GNOT") {
		t.Fatalf("missing formatted price in SVG: %s", svg1)
	}
}

func TestRenderProfileBadge(t *testing.T) {
	svg := RenderProfileBadge("reza", "Reza <Builder>", 4, 18, 9, 4200000)
	if !strings.Contains(svg, "@reza") || !strings.Contains(svg, "4.2 GNOT") {
		t.Fatalf("missing expected badge fields: %s", svg)
	}
	if strings.Contains(svg, "<Builder>") {
		t.Fatal("displayName was not XML-escaped")
	}
}
