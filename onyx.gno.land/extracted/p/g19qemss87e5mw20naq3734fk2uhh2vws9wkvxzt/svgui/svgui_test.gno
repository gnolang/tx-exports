package svgui

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestXMLEscapeBlocksInjection(t *testing.T) {
	payload := `<script>alert("xss") & 'steal'</script>` + "\x00\x07"
	escaped := XMLEscape(payload)
	if strings.Contains(escaped, "<script>") || strings.Contains(escaped, "</script>") {
		t.Fatalf("raw script tag survived escaping: %s", escaped)
	}
	if !strings.Contains(escaped, "&lt;script&gt;") || !strings.Contains(escaped, "&quot;xss&quot;") || !strings.Contains(escaped, "&amp;") || !strings.Contains(escaped, "&#39;steal&#39;") {
		t.Fatalf("missing expected XML entities in: %s", escaped)
	}
	if strings.ContainsRune(escaped, '\x00') || strings.ContainsRune(escaped, '\x07') {
		t.Fatalf("control bytes survived XMLEscape")
	}
}

func TestFormatUGNOT(t *testing.T) {
	if got := FormatUGNOT(250_000); got != "250,000 ugnot" {
		t.Fatalf("unexpected small format: %s", got)
	}
	if got := FormatUGNOT(1_500_000); got != "1.50 GNOT" {
		t.Fatalf("unexpected GNOT format: %s", got)
	}
	if got := FormatUGNOT(1_050_000); got != "1.05 GNOT" {
		t.Fatalf("unexpected zero-padded cent format: %s", got)
	}
}

func TestRenderBucketGaugeAndDataURI(t *testing.T) {
	hostileLabel := `Agent <script>evil("x")</script>`
	svg := RenderBucketGauge(hostileLabel, 350_000, 500_000, 600_000, 2_000_000, "ACTIVE")

	if !strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg"`) || !strings.HasSuffix(svg, `</svg>`) {
		t.Fatalf("invalid SVG envelope: %s", svg[:80])
	}
	if strings.Contains(svg, "<script>") {
		t.Fatal("XSS FAILURE: raw <script> appeared inside bucket gauge SVG")
	}
	if !strings.Contains(svg, "70%") {
		t.Fatal("expected 70% bucket gauge reading")
	}

	uri := DataURI(svg)
	const prefix = "data:image/svg+xml;base64,"
	if !strings.HasPrefix(uri, prefix) {
		t.Fatalf("DataURI missing required gnoweb prefix: %s", uri[:40])
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(uri, prefix))
	if err != nil {
		t.Fatalf("DataURI failed base64 round-trip: %v", err)
	}
	if string(raw) != svg {
		t.Fatal("decoded SVG did not match source")
	}

	md := MarkdownImage("Gauge [evil]", svg)
	if !strings.HasPrefix(md, "![Gauge evil](data:image/svg+xml;base64,") {
		t.Fatalf("unexpected markdown image output: %s", md[:60])
	}
}

func TestRenderDelegationTreeHierarchy(t *testing.T) {
	nodes := []TreeNode{
		{
			ID: 1, ParentID: 0, Depth: 1, Label: "Coordinator",
			Grantee: "g1coordinator00000000000000000000000001", Status: "ACTIVE",
			MaxPerTx: 100_000, BucketRem: 400_000, BucketCap: 500_000,
			Spent: 100_000, Allowance: 2_000_000, TargetRealm: "*",
		},
		{
			ID: 2, ParentID: 1, Depth: 2, Label: `Worker <img src=x>`,
			Grantee: "g1worker0000000000000000000000000000002", Status: "REVOKED",
			MaxPerTx: 25_000, BucketRem: 0, BucketCap: 100_000,
			Spent: 50_000, Allowance: 200_000, TargetRealm: "gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		},
	}

	svg := RenderDelegationTree(`DAO <script>x</script>`, 5_000_000, false, nodes)
	if !strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg"`) {
		t.Fatal("delegation tree SVG missing xmlns")
	}
	if strings.Contains(svg, "<script>") || strings.Contains(svg, "<img") {
		t.Fatal("XSS FAILURE: unescaped tag in delegation tree SVG")
	}
	if !strings.Contains(svg, `stroke-dasharray="5,4"`) {
		t.Fatal("expected dashed connector for REVOKED capability node")
	}
}

func TestRenderAuditStrip(t *testing.T) {
	events := []AuditBar{
		{ID: 1, Outcome: "ALLOWED", Action: "ExecuteTransfer", Amount: 20_000, Timestamp: 100},
		{ID: 2, Outcome: "BLOCKED_RATE_LIMIT", Action: "TryExecuteTransfer", Amount: 90_000, Timestamp: 105},
		{ID: 3, Outcome: "BLOCKED_SCOPE", Action: "VerifyAndConsume", Amount: 50_000, Timestamp: 110},
		{ID: 4, Outcome: "REVOKED", Action: "RevokeSubtree", Amount: 0, Timestamp: 115},
	}
	svg := RenderAuditStrip(events)
	if !strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg"`) || !strings.HasSuffix(svg, `</svg>`) {
		t.Fatal("invalid audit strip SVG")
	}
	if !strings.Contains(svg, "ALLOWED: 1") || !strings.Contains(svg, "BLK LIMIT: 1") || !strings.Contains(svg, "BLK SCOPE: 1") {
		t.Fatalf("audit strip counts missing in SVG: %s", svg)
	}
}
