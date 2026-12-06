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
		Title:         "Quiet Publishing for Independent Writers",
		AuthorHandle:  "clara",
		Slug:          "quiet-publishing",
		Serial:        1,
		MaxSupply:     50,
		PriceUgnot:    2500000,
		CollectorAddr: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
		BlockHeight:   12345,
		ContentHash:   "a1b2c3d4e5f67890",
	}
	svg1 := RenderEditionCard(opts)
	svg2 := RenderEditionCard(opts)
	if svg1 != svg2 {
		t.Fatal("RenderEditionCard must be deterministic")
	}
	if !strings.HasPrefix(svg1, "<svg ") || !strings.HasSuffix(svg1, "</svg>") {
		t.Fatal("invalid SVG wrapper")
	}
	if !strings.Contains(svg1, "NO. 001 / 050") {
		t.Fatalf("missing edition serial in SVG: %s", svg1)
	}
	if !strings.Contains(svg1, "2.5 GNOT") {
		t.Fatalf("missing formatted price in SVG: %s", svg1)
	}
	if !strings.Contains(svg1, "SHA256: a1b2c3d4e5f67890") {
		t.Fatalf("missing SHA256 provenance stamp in SVG: %s", svg1)
	}
}

func TestRenderEditionDataURI(t *testing.T) {
	uri := RenderEditionDataURI(EditionCardOptions{
		TokenID:       1,
		Title:         "Open Edition Essay",
		AuthorHandle:  "clara",
		Slug:          "open-essay",
		Serial:        1,
		MaxSupply:     0,
		PriceUgnot:    0,
		CollectorAddr: "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0",
		BlockHeight:   100,
	})
	if !strings.HasPrefix(uri, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG data URI, got prefix: %s", uri[:32])
	}
	if len(uri) < 200 {
		t.Fatalf("data URI unexpectedly short: %d", len(uri))
	}
}

func TestRenderProfileBadge(t *testing.T) {
	svg := RenderProfileBadge("clara", "Clara <Writer>", 4, 18, 9, 4200000)
	if !strings.Contains(svg, "@clara") || !strings.Contains(svg, "4.2 GNOT") {
		t.Fatalf("missing expected badge fields: %s", svg)
	}
	if strings.Contains(svg, "<Writer>") {
		t.Fatal("displayName was not XML-escaped")
	}
}

func TestShortAddrAndTruncate(t *testing.T) {
	short := ShortAddr("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	if short != "g1dmt3sa5u...c03xc0" {
		t.Fatalf("unexpected ShortAddr: %s", short)
	}
	if Truncate("short", 10) != "short" {
		t.Fatal("Truncate modified short string")
	}
	if Truncate("abcdefghijklmnop", 8) != "abcde..." {
		t.Fatalf("unexpected Truncate: %s", Truncate("abcdefghijklmnop", 8))
	}
}
