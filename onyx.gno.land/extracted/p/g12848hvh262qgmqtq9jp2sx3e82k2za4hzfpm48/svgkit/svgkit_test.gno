package svgkit

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestEscapeXML(t *testing.T) {
	xss := `<script>alert("x")</script>`
	got := EscapeXML(xss)
	want := `&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;`
	if got != want {
		t.Fatalf("EscapeXML(%q) = %q, want %q", xss, got, want)
	}

	allSpecial := `A & B < C > "D" 'E'`
	gotSpecial := EscapeXML(allSpecial)
	wantSpecial := `A &amp; B &lt; C &gt; &quot;D&quot; &#39;E&#39;`
	if gotSpecial != wantSpecial {
		t.Fatalf("EscapeXML(%q) = %q, want %q", allSpecial, gotSpecial, wantSpecial)
	}

	// Ensure disallowed XML 1.0 control bytes are stripped while valid whitespace remains.
	ctrl := "hello\x00\x07\tworld\n"
	gotCtrl := EscapeXML(ctrl)
	wantCtrl := "hello\tworld\n"
	if gotCtrl != wantCtrl {
		t.Fatalf("EscapeXML control stripping = %q, want %q", gotCtrl, wantCtrl)
	}
}

func TestSVGDataURI(t *testing.T) {
	raw := `<svg xmlns="http://www.w3.org/2000/svg"><rect fill="#0f172a"/><text>(100%)</text></svg>`
	uri := SVGDataURI(raw)

	const prefix = "data:image/svg+xml;utf8,"
	if !strings.HasPrefix(uri, prefix) {
		t.Fatalf("SVGDataURI missing prefix %q: %q", prefix, uri)
	}

	payload := uri[len(prefix):]
	forbidden := []string{"#", "<", ">", "\"", "'", " ", "(", ")", "\n", "\r"}
	for _, ch := range forbidden {
		if strings.Contains(payload, ch) {
			t.Fatalf("SVGDataURI payload contains unencoded %q: %q", ch, payload)
		}
	}

	if !strings.Contains(payload, "%230f172a") {
		t.Fatalf("SVGDataURI did not percent-encode hex color #: %q", payload)
	}
	if !strings.Contains(payload, "%28100%25%29") {
		t.Fatalf("SVGDataURI did not percent-encode parentheses and percent: %q", payload)
	}
}

func TestIdenticon(t *testing.T) {
	alice := testutils.TestAddress("alice").String()
	bob := testutils.TestAddress("bob").String()

	svgAlice1 := Identicon(alice, 64)
	svgAlice2 := Identicon(alice, 64)
	svgBob := Identicon(bob, 64)

	if svgAlice1 != svgAlice2 {
		t.Fatalf("Identicon is not deterministic for identical address %q", alice)
	}
	if svgAlice1 == svgBob {
		t.Fatalf("Identicon collided for distinct addresses %q and %q", alice, bob)
	}

	if !strings.HasPrefix(svgAlice1, "<svg ") || !strings.HasSuffix(svgAlice1, "</svg>") {
		t.Fatalf("Identicon did not return valid SVG envelope: %q", svgAlice1)
	}
	if !strings.Contains(svgAlice1, `fill="#0f172a"`) {
		t.Fatalf("Identicon missing dark background #0f172a")
	}
	if !strings.Contains(svgAlice1, `width="64" height="64"`) {
		t.Fatalf("Identicon missing requested dimensions")
	}

	// Verify horizontal symmetry: column 0 (x=10) mirrors column 4 (x=50),
	// and column 1 (x=20) mirrors column 3 (x=40) across every row.
	rows := []string{"10", "20", "30", "40", "50"}
	for _, y := range rows {
		c0 := strings.Contains(svgAlice1, `<rect x="10" y="`+y+`"`)
		c4 := strings.Contains(svgAlice1, `<rect x="50" y="`+y+`"`)
		if c0 != c4 {
			t.Fatalf("Identicon row y=%s not symmetric for cols 0/4", y)
		}
		c1 := strings.Contains(svgAlice1, `<rect x="20" y="`+y+`"`)
		c3 := strings.Contains(svgAlice1, `<rect x="40" y="`+y+`"`)
		if c1 != c3 {
			t.Fatalf("Identicon row y=%s not symmetric for cols 1/3", y)
		}
	}

	// Non-positive size falls back to default 64x64.
	svgDefault := Identicon(alice, 0)
	if !strings.Contains(svgDefault, `width="64" height="64"`) {
		t.Fatalf("Identicon did not apply default size for size=0")
	}

	// Malicious address input is escaped safely.
	svgXSS := Identicon(`<script>alert("x")</script>`, 48)
	if strings.Contains(svgXSS, "<script>") {
		t.Fatalf("Identicon failed to escape XSS payload in title")
	}
}

func TestBarChart(t *testing.T) {
	items := []BarItem{
		{Label: "Validators", Value: 120, Color: "#38bdf8"},
		{Label: "Realms", Value: 45, Color: "#34d399"},
		{Label: "Packages", Value: 15, Color: ""},
	}

	svg := BarChart("Onyx Metrics", items, 480)
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("BarChart did not return valid SVG envelope")
	}
	if !strings.Contains(svg, `fill="#0f172a"`) {
		t.Fatalf("BarChart missing dark background")
	}
	if !strings.Contains(svg, "Onyx Metrics") || !strings.Contains(svg, "Validators") || !strings.Contains(svg, "120") {
		t.Fatalf("BarChart missing expected title, label, or value")
	}
	if !strings.Contains(svg, `fill="#38bdf8"`) || !strings.Contains(svg, `fill="#34d399"`) {
		t.Fatalf("BarChart missing expected bar colors")
	}

	// Empty slice handling.
	emptySVG := BarChart("Empty Chart", nil, 400)
	if !strings.HasPrefix(emptySVG, "<svg ") || !strings.Contains(emptySVG, "No data available") {
		t.Fatalf("BarChart did not handle empty slice gracefully: %q", emptySVG)
	}

	// Zero max value handling (must not divide by zero).
	zeroItems := []BarItem{
		{Label: "Alpha", Value: 0, Color: "#38bdf8"},
		{Label: "Beta", Value: 0, Color: "#34d399"},
	}
	zeroSVG := BarChart("All Zero", zeroItems, 400)
	if !strings.Contains(zeroSVG, "Alpha") || !strings.Contains(zeroSVG, ">0</text>") {
		t.Fatalf("BarChart did not render zero values cleanly")
	}

	// Large int64 values must scale without integer overflow.
	largeItems := []BarItem{
		{Label: "Treasury", Value: 1000000000000000000, Color: "#a78bfa"},
		{Label: "Grants", Value: 500000000000000000, Color: "#22d3ee"},
	}
	largeSVG := BarChart("Large Scale", largeItems, 500)
	if !strings.Contains(largeSVG, "1000000000000000000") || !strings.Contains(largeSVG, "500000000000000000") {
		t.Fatalf("BarChart failed to render large int64 values")
	}

	// XSS protection on title, labels, and color attributes.
	xssItems := []BarItem{
		{Label: `<img src=x onerror=alert(1)>`, Value: 10, Color: `" onload="alert(1)`},
	}
	xssSVG := BarChart(`<script>alert("t")</script>`, xssItems, 400)
	if strings.Contains(xssSVG, "<script>") || strings.Contains(xssSVG, "<img ") || strings.Contains(xssSVG, `onload="alert`) {
		t.Fatalf("BarChart leaked unescaped XSS payload: %q", xssSVG)
	}
}

func TestSparkline(t *testing.T) {
	svg := Sparkline([]int64{10, 25, 15, 40, 30}, 160, 40, "#34d399")
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("Sparkline did not return valid SVG envelope")
	}
	if !strings.Contains(svg, "<polyline ") || !strings.Contains(svg, `stroke="#34d399"`) {
		t.Fatalf("Sparkline missing polyline or stroke color")
	}

	// Empty slice (< 2 items).
	emptySVG := Sparkline(nil, 120, 32, "#38bdf8")
	if !strings.HasPrefix(emptySVG, "<svg ") || !strings.Contains(emptySVG, "<line ") {
		t.Fatalf("Sparkline did not handle empty slice cleanly")
	}

	// Single-item slice (< 2 items).
	singleSVG := Sparkline([]int64{42}, 120, 32, "#38bdf8")
	if !strings.HasPrefix(singleSVG, "<svg ") || !strings.Contains(singleSVG, "<circle ") {
		t.Fatalf("Sparkline did not handle single-item slice cleanly")
	}

	// All-zero / constant slice (span == 0 must not divide by zero).
	flatSVG := Sparkline([]int64{0, 0, 0, 0}, 120, 32, "#fbbf24")
	if !strings.Contains(flatSVG, "<polyline ") || !strings.Contains(flatSVG, "points=") {
		t.Fatalf("Sparkline did not render constant/zero slice cleanly")
	}

	// Negative to positive span.
	signedSVG := Sparkline([]int64{-100, 0, 100}, 120, 40, "#fb7185")
	if !strings.Contains(signedSVG, "<polyline ") {
		t.Fatalf("Sparkline failed on negative-to-positive range")
	}

	// Invalid color injection falls back safely.
	xssSVG := Sparkline([]int64{1, 2, 3}, 120, 40, `" onclick="alert(1)`)
	if strings.Contains(xssSVG, "onclick") {
		t.Fatalf("Sparkline leaked unsafe strokeColor attribute")
	}
}

func TestBadge(t *testing.T) {
	svg := Badge("network", "onyx-1", "#10b981")
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("Badge did not return valid SVG envelope")
	}
	if !strings.Contains(svg, `rx="11"`) {
		t.Fatalf("Badge missing pill border radius")
	}
	if !strings.Contains(svg, ">network</text>") || !strings.Contains(svg, ">onyx-1</text>") {
		t.Fatalf("Badge missing label or value text")
	}
	if !strings.Contains(svg, `fill="#10b981"`) {
		t.Fatalf("Badge missing custom background color")
	}
	if !strings.Contains(svg, `fill="#ffffff"`) {
		t.Fatalf("Badge should use white text on dark/saturated background")
	}

	// Bright yellow badge should automatically switch to dark slate text for readability.
	lightSVG := Badge("status", "warning", "#facc15")
	if !strings.Contains(lightSVG, `fill="#0f172a"`) {
		t.Fatalf("Badge should use dark text on bright hex background")
	}

	// Empty inputs and empty color fall back gracefully.
	emptySVG := Badge("", "", "")
	if !strings.HasPrefix(emptySVG, "<svg ") || !strings.Contains(emptySVG, `fill="#0284c7"`) {
		t.Fatalf("Badge did not handle empty inputs gracefully")
	}

	// XSS protection on label, value, and color.
	xssSVG := Badge(`<script>1</script>`, `"<b>2</b>"`, `red" onmouseover="alert(1)`)
	if strings.Contains(xssSVG, "<script>") || strings.Contains(xssSVG, "<b>") || strings.Contains(xssSVG, "onmouseover") {
		t.Fatalf("Badge leaked unescaped XSS payload: %q", xssSVG)
	}
}
