package ringsvg

import (
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
)

func decodeMarkdownSVG(t *testing.T, md string) string {
	t.Helper()
	const prefix = "(data:image/svg+xml;base64,"
	idx := strings.Index(md, prefix)
	if idx < 0 || !strings.HasSuffix(md, ")") {
		t.Fatalf("expected markdown base64 SVG image, got: %s", md)
	}
	b64 := md[idx+len(prefix) : len(md)-1]
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		t.Fatalf("invalid base64 payload: %v", err)
	}
	svg := string(raw)
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("decoded payload is not valid SVG document: %s", svg[:minInt(len(svg), 120)])
	}
	return svg
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func TestIntegerTrigAndISqrt(t *testing.T) {
	if Sin1000(0) != 0 || Cos1000(0) != 1000 {
		t.Fatalf("0 deg trig wrong: sin=%d cos=%d", Sin1000(0), Cos1000(0))
	}
	if Sin1000(90) != 1000 || Cos1000(90) != 0 {
		t.Fatalf("90 deg trig wrong: sin=%d cos=%d", Sin1000(90), Cos1000(90))
	}
	if Sin1000(-90) != -1000 || Cos1000(-90) != 0 {
		t.Fatalf("-90 deg trig wrong: sin=%d cos=%d", Sin1000(-90), Cos1000(-90))
	}
	if Sin1000(180) != 0 || Cos1000(180) != -1000 {
		t.Fatalf("180 deg trig wrong: sin=%d cos=%d", Sin1000(180), Cos1000(180))
	}
	// Verify unit-circle identity sin^2 + cos^2 ~= 1,000,000 across all 360 degrees.
	for deg := 0; deg < 360; deg++ {
		s := Sin1000(deg)
		c := Cos1000(deg)
		sum := s*s + c*c
		if sum < 997_000 || sum > 1_003_000 {
			t.Fatalf("deg=%d violated unit circle identity: sin=%d cos=%d sum=%d", deg, s, c, sum)
		}
	}
	if ISqrt(0) != 0 || ISqrt(1) != 1 || ISqrt(144) != 12 || ISqrt(1000000) != 1000 {
		t.Fatal("ISqrt failed exact squares")
	}
}

func TestRenderClearingGraphValidBase64AndMultiNodeTopology(t *testing.T) {
	nodes := []NodeInfo{
		{ID: "g1alice", Label: "Auditor", NetPos: 1_000_000},
		{ID: "g1bob", Label: "Indexer", NetPos: 1_000_000},
		{ID: "g1carol", Label: "Designer", NetPos: -500_000},
		{ID: "g1dave", Label: "Infra", NetPos: -1_500_000},
	}
	edges := []GraphEdge{
		{ID: 1, From: "g1alice", To: "g1bob", OriginalAmount: 4_000_000, Remaining: 1_000_000, ClearedAmount: 3_000_000, Status: "active"},
		{ID: 2, From: "g1bob", To: "g1carol", OriginalAmount: 3_000_000, Remaining: 0, ClearedAmount: 3_000_000, Status: "cleared"},
		{ID: 3, From: "g1carol", To: "g1dave", OriginalAmount: 3_500_000, Remaining: 500_000, ClearedAmount: 3_000_000, Status: "active"},
		{ID: 4, From: "g1dave", To: "g1alice", OriginalAmount: 5_000_000, Remaining: 2_000_000, ClearedAmount: 3_000_000, Status: "active"},
		// Reverse edge to verify bidirectional non-overlapping curve paths
		{ID: 5, From: "g1bob", To: "g1alice", OriginalAmount: 250_000, Remaining: 250_000, ClearedAmount: 0, Status: "active"},
	}
	hi := map[uint64]bool{1: true, 2: true, 3: true, 4: true}

	md := RenderClearingGraph(nodes, edges, hi, "Builder Guild Ring #1")
	svg := decodeMarkdownSVG(t, md)

	if !strings.Contains(svg, "Auditor") || !strings.Contains(svg, "Indexer") || !strings.Contains(svg, "Designer") || !strings.Contains(svg, "Infra") {
		t.Fatal("rendered SVG missing expected vertex labels")
	}
	if !strings.Contains(svg, `stroke-dasharray="6 4"`) {
		t.Fatal("rendered SVG missing dashed arc for cleared cycle edge")
	}
	if !strings.Contains(svg, "<polygon points=") {
		t.Fatal("rendered SVG missing directional polygon arrowheads")
	}
	if !strings.Contains(svg, "4 participants | 5 edges") {
		t.Fatalf("rendered SVG missing accurate participant/edge footer")
	}
}

func TestXMLInjectionEscaping(t *testing.T) {
	hostileTitle := `<script>alert("xss")</script> & 'evil'`
	nodes := []NodeInfo{
		{ID: "n1", Label: `<img onerror=1>`, NetPos: 500},
		{ID: "n2", Label: `Bob " & <tag>`, NetPos: -500},
	}
	edges := []GraphEdge{
		{ID: 1, From: "n1", To: "n2", OriginalAmount: 500, Remaining: 500, Status: "active"},
	}

	md := RenderClearingGraph(nodes, edges, nil, hostileTitle)
	svg := decodeMarkdownSVG(t, md)

	if strings.Contains(svg, "<script>") || strings.Contains(svg, "<img ") || strings.Contains(svg, "<tag>") {
		t.Fatalf("XML INJECTION FAILURE: raw HTML tag leaked into SVG")
	}
	if !strings.Contains(svg, "&lt;script&gt;") || !strings.Contains(svg, "&lt;img ") {
		t.Fatal("expected XML-escaped entities in SVG output")
	}
	if escaped := XMLEscape(`<img onerror="x">&'`); escaped != `&lt;img onerror=&quot;x&quot;&gt;&amp;&#39;` {
		t.Fatalf("unexpected XMLEscape output: %s", escaped)
	}
}

func TestEmptyGraphAndLargeNodeCapSafety(t *testing.T) {
	// Empty graph must still produce valid base64 SVG without panicking.
	mdEmpty := RenderClearingGraph(nil, nil, nil, "")
	svgEmpty := decodeMarkdownSVG(t, mdEmpty)
	if !strings.Contains(svgEmpty, "No Obligations Recorded Yet") {
		t.Fatal("empty graph SVG missing clean empty-state prompt")
	}

	// 15-node ring exceeds maxNodes=12 -> must cap cleanly and show "+3 more".
	nodes := make([]NodeInfo, 15)
	for i := 0; i < 15; i++ {
		nodes[i] = NodeInfo{ID: "u" + strconv.Itoa(i), Label: "Node" + strconv.Itoa(i), NetPos: 0}
	}
	edges := []GraphEdge{
		{ID: 1, From: "u0", To: "u1", OriginalAmount: 1000, Remaining: 1000, Status: "active"},
	}
	mdCap := RenderClearingGraph(nodes, edges, nil, "Large Guild")
	svgCap := decodeMarkdownSVG(t, mdCap)
	if !strings.Contains(svgCap, "+3 more") {
		t.Fatal("large graph should indicate +3 more capped participants")
	}
}

func TestRenderLiquidityGauge(t *testing.T) {
	// 15.5 GNOT gross, 12.0 GNOT cycle-cleared (77.4%), 1.5 GNOT cash settled, 2.0 GNOT residual.
	md := RenderLiquidityGauge(15_500_000, 12_000_000, 1_500_000)
	svg := decodeMarkdownSVG(t, md)

	if !strings.Contains(svg, "77.4%") {
		t.Fatal("liquidity gauge missing expected 77.4% zero-cash ratio")
	}
	if !strings.Contains(svg, "12.00 GNOT") || !strings.Contains(svg, "1.50 GNOT") || !strings.Contains(svg, "2.00 GNOT") {
		t.Fatal("liquidity gauge missing exact formatted breakdown figures")
	}

	// Zero-value safety check.
	mdZero := RenderLiquidityGauge(0, 0, 0)
	svgZero := decodeMarkdownSVG(t, mdZero)
	if !strings.Contains(svgZero, "0.0%") {
		t.Fatal("zero liquidity gauge should render 0.0%")
	}
}

func TestRenderAuditStripVerifiedAndViolation(t *testing.T) {
	mdOk := RenderAuditStrip(3, 5, true, 0)
	svgOk := decodeMarkdownSVG(t, mdOk)
	if !strings.Contains(svgOk, "NET CONSERVATION PROOF: VERIFIED (DRIFT = 0 ugnot)") {
		t.Fatal("verified audit strip missing expected proof banner")
	}

	mdFail := RenderAuditStrip(1, 1, false, 42)
	svgFail := decodeMarkdownSVG(t, mdFail)
	if !strings.Contains(svgFail, "VIOLATION (DRIFT = 42 ugnot)") {
		t.Fatal("violation audit strip missing drift readout")
	}
}
