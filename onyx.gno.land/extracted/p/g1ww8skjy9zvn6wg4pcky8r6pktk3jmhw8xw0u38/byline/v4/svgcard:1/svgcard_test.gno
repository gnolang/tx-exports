package svgcard

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestEscapeXML(t *testing.T) {
	got := EscapeXML(`<script>"a" & 'b'</script>`)
	want := `&lt;script&gt;&quot;a&quot; &amp; &#39;b&#39;&lt;/script&gt;`
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestFormatGNOTAndBps(t *testing.T) {
	if FormatGNOT(0) != "0 GNOT" {
		t.Fatalf("zero format mismatch")
	}
	if FormatGNOT(1500000) != "1.5 GNOT" {
		t.Fatalf("1.5 GNOT mismatch: %s", FormatGNOT(1500000))
	}
	if FormatGNOT(2000000) != "2 GNOT" {
		t.Fatalf("2 GNOT mismatch: %s", FormatGNOT(2000000))
	}
	if FormatBpsPercent(500) != "5%" {
		t.Fatalf("500 bps mismatch: %s", FormatBpsPercent(500))
	}
	if FormatBpsPercent(334) != "3.34%" {
		t.Fatalf("334 bps mismatch: %s", FormatBpsPercent(334))
	}
}

func TestRenderEditionCardAndDataURI(t *testing.T) {
	opts := EditionCardOptions{
		TokenID:       7,
		Title:         "On-Chain Publishing & <Safety>",
		AuthorHandle:  "clara",
		Slug:          "on-chain-publishing",
		Serial:        1,
		MaxSupply:     50,
		PriceUgnot:    1500000,
		CollectorAddr: "g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38",
		BlockHeight:   1655090,
		ContentHash:   "abcdef1234567890abcdef",
	}
	svg := RenderEditionCard(opts)
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("invalid SVG envelope")
	}
	if strings.Contains(svg, "<Safety>") {
		t.Fatalf("unescaped XML found in SVG")
	}
	if !strings.Contains(svg, "NO. 001 / 050") {
		t.Fatalf("missing edition serial stamp")
	}
	uri := RenderEditionDataURI(opts)
	if !strings.HasPrefix(uri, "data:image/svg+xml;base64,") {
		t.Fatalf("invalid data URI prefix")
	}
	metaURI := RenderEditionMetadataURI(opts)
	if !strings.HasPrefix(metaURI, "data:application/json;base64,") {
		t.Fatalf("invalid metadata JSON URI prefix")
	}
	rawJSON, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(metaURI, "data:application/json;base64,"))
	if err != nil {
		t.Fatalf("metadata base64 decode failed: %v", err)
	}
	if !strings.Contains(string(rawJSON), `"image":"data:image/svg+xml;base64,`) {
		t.Fatalf("decoded metadata missing embedded SVG image URI: %s", string(rawJSON))
	}
}

func TestRenderCitationGraphSVG(t *testing.T) {
	svg := RenderCitationGraphSVG(3, "Composing Royalties", "marcus", []CitationNode{
		{PostID: 1, Title: "Permanent Essays", AuthorHandle: "clara", ShareBps: 500},
		{PostID: 2, Title: "Storage Mechanics", AuthorHandle: "elena", ShareBps: 500},
	})
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("invalid citation graph svg")
	}
	if !strings.Contains(svg, "POST #3") || !strings.Contains(svg, "@clara") || !strings.Contains(svg, "5%") {
		t.Fatalf("citation graph missing expected nodes")
	}
}

func TestRenderProfileBadge(t *testing.T) {
	svg := RenderProfileBadge("clara", "Clara Vance", 4, 12, 9, 5500000)
	if !strings.Contains(svg, "Clara Vance") || !strings.Contains(svg, "5.5 GNOT") {
		t.Fatalf("profile badge missing fields")
	}
}

func TestRenderProtocolGraphSVG(t *testing.T) {
	svg := RenderProtocolGraphSVG([]GraphArticleNode{
		{PostID: 1, Title: "Root Essay <1>", AuthorHandle: "clara", CitedPostIDs: nil, CitationEarnedUgnot: 500000},
		{PostID: 2, Title: "Follow-up", AuthorHandle: "marcus", CitedPostIDs: []uint64{1}, CitationEarnedUgnot: 100000},
	})
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("invalid protocol graph svg")
	}
	if !strings.Contains(svg, "&lt;1&gt;") || !strings.Contains(svg, "<path ") {
		t.Fatalf("protocol graph missing XML escaping or edge path")
	}
}
