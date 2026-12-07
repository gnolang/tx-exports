package clockwork

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// orderFlow is a 12-state workflow with branches, a back edge and a side
// exit, used for the layout checks.
func orderFlow(t *testing.T) Workflow {
	w, err := Parse("of", "Order",
		"cart=Cart, placed=Placed, paid=Paid, packed=Packed, on_hold=On hold, shipped=Shipped, "+
			"delivered=Delivered, disputed=Disputed, returned=Returned, closed*=Closed, "+
			"cancelled*=Cancelled, refunded*=Refunded",
		"place: cart > placed; pay: placed > paid; cancel: placed > cancelled; pack: paid > packed; "+
			"hold: packed > on_hold; release: on_hold > packed; ship: packed > shipped; "+
			"deliver: shipped > delivered; dispute: delivered > disputed; settle: disputed > closed; "+
			"close: delivered > closed; return: delivered > returned; refund: returned > refunded; "+
			"refund_paid: paid > refunded")
	urequire.NoError(t, err)
	urequire.Equal(t, 12, len(w.States))
	return w
}

// chain builds a straight workflow of n states, s0 -> s1 -> ... -> s(n-1).
func chain(t *testing.T, n int) Workflow {
	states, trans := "", ""
	for i := 0; i < n; i++ {
		if i > 0 {
			states += ", "
			trans += "; "
		}
		states += "s" + itoa(i)
		if i+1 < n {
			trans += "t" + itoa(i) + ": s" + itoa(i) + " > s" + itoa(i+1)
		}
	}
	w, err := Parse("ch", "Chain", states, strings.TrimSuffix(trans, "; "))
	urequire.NoError(t, err)
	return w
}

func itoa(i int) string {
	if i < 10 {
		return string(rune('0' + i))
	}
	return string(rune('0'+i/10)) + string(rune('0'+i%10))
}

// assertDisjoint fails if any two state boxes overlap or touch.
func assertDisjoint(t *testing.T, nodes []node) {
	t.Helper()
	for i := 0; i < len(nodes); i++ {
		for j := i + 1; j < len(nodes); j++ {
			a, b := nodes[i], nodes[j]
			apart := a.x+boxW < b.x || b.x+boxW < a.x || a.y+boxH < b.y || b.y+boxH < a.y
			if !apart {
				t.Errorf("boxes %s (%d,%d) and %s (%d,%d) overlap", a.id, a.x, a.y, b.id, b.x, b.y)
			}
		}
	}
}

func TestSVGTwelveStatesDoNotOverlap(t *testing.T) {
	nodes, _ := layout(orderFlow(t))
	uassert.Equal(t, 12, len(nodes))
	assertDisjoint(t, nodes)
}

func TestSVGMaxStatesChainWrapsWithoutOverlap(t *testing.T) {
	nodes, index := layout(chain(t, MaxStates))
	assertDisjoint(t, nodes)
	// 16 layers snake into 4 bands of at most 5 columns: nothing runs off to the right.
	for _, n := range nodes {
		if n.x > (maxCols-1)*colStep {
			t.Errorf("state %s at x=%d is past the last column", n.id, n.x)
		}
	}
	// The second band runs right to left, so s5 sits under s4.
	uassert.Equal(t, nodes[index["s4"]].x, nodes[index["s5"]].x)
	uassert.True(t, nodes[index["s5"]].y > nodes[index["s4"]].y)
}

func TestSVGLayoutColumnsFollowDepth(t *testing.T) {
	nodes, index := layout(handshake(t))
	uassert.Equal(t, 0, nodes[index["proposed"]].layer)
	uassert.Equal(t, 1, nodes[index["accepted"]].layer)
	uassert.Equal(t, 1, nodes[index["rejected"]].layer)
	uassert.Equal(t, 2, nodes[index["done"]].layer)
	// accepted and rejected share a column, one row apart.
	uassert.Equal(t, nodes[index["accepted"]].x, nodes[index["rejected"]].x)
	uassert.Equal(t, rowStep, nodes[index["rejected"]].y-nodes[index["accepted"]].y)
}

func TestSVGEscapesLabels(t *testing.T) {
	w, err := NewWorkflow("x", "Esc", "a",
		[]State{{ID: "a", Label: `<b>"Q"&A</b>`}, {ID: "z", Label: "End", Terminal: true}},
		[]Transition{{Name: "go", From: "a", To: "z", Role: RoleAny}})
	urequire.NoError(t, err)
	out := DiagramSVG(w, Instance{})
	uassert.True(t, strings.Contains(out, "&lt;b&gt;&#34;Q&#34;&amp;A&lt;/b&gt;"), "label not escaped: "+out)
	uassert.False(t, strings.Contains(out, "<b>"), "raw tag leaked into the SVG")
	uassert.False(t, strings.Contains(out, `"Q"`), "raw quote leaked into the SVG")
}

func TestSVGLongLabelIsClipped(t *testing.T) {
	long := "A label far too long to fit in one box"
	w, err := NewWorkflow("x", "Long", "a",
		[]State{{ID: "a", Label: long}, {ID: "z", Label: "End", Terminal: true}},
		[]Transition{{Name: "go", From: "a", To: "z", Role: RoleAny}})
	urequire.NoError(t, err)
	out := DiagramSVG(w, Instance{})
	uassert.False(t, strings.Contains(out, long))
	uassert.True(t, strings.Contains(out, ">A label far too l…</text>"))
}

func TestSVGPlainWorkflowHasNoSignature(t *testing.T) {
	out := DiagramSVG(handshake(t), Instance{})
	uassert.False(t, strings.Contains(out, `class="ring`), "no ring without an instance")
	uassert.False(t, strings.Contains(out, ` last"`), "no copper arrow without an instance")
	uassert.Equal(t, 2, strings.Count(out, `class="n t"`), "done and rejected get a double border")
}

func TestSVGCurrentStateAndLastTransition(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)

	fresh := DiagramSVG(w, in)
	uassert.Equal(t, 1, strings.Count(fresh, `class="ring cur"`))
	uassert.False(t, strings.Contains(fresh, `class="e last"`), "a fresh instance has no last transition")

	in, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)
	out := DiagramSVG(w, in)
	uassert.Equal(t, 1, strings.Count(out, `class="ring cur"`))
	uassert.Equal(t, 1, strings.Count(out, `class="e last"`))
	uassert.Equal(t, 1, strings.Count(out, `class="h last"`))
	uassert.Equal(t, 1, strings.Count(out, `class="l last">accept</text>`))
	// The ring is drawn around the accepted box, which sits in column 1, row 0.
	uassert.True(t, strings.Contains(out, `<rect x="214" y="-6" width="148" height="52" rx="10" ry="10" fill="none" class="ring cur"/>`), out)
}

func TestSVGNeedsReviewUsesWarnRing(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	in, _ = Apply(w, in, "accept", bob, 7, 11) // stale version: flagged, not moved
	urequire.True(t, in.NeedsReview)
	out := DiagramSVG(w, in)
	uassert.Equal(t, 1, strings.Count(out, `class="ring cur review"`))
	uassert.True(t, strings.Contains(out, ".ring.review{stroke:#B26A00"))
	uassert.False(t, strings.Contains(out, `class="e last"`), "a conflict is not a transition")
}

func TestSVGOnlyBrandColours(t *testing.T) {
	brand := map[string]bool{
		"#FBF8F2": true, "#FFFFFF": true, "#1C1A17": true, "#5C5750": true,
		"#DDD6C8": true, "#8C8C00": true, "#C77D2A": true, "#B26A00": true,
	}
	w := handshake(t)
	in := startHandshake(t, w)
	out := DiagramSVG(w, in) + DiagramSVG(orderFlow(t), Instance{})
	for i := 0; i < len(out); i++ {
		if out[i] != '#' || i+7 > len(out) {
			continue
		}
		hex := out[i : i+7]
		if !brand[hex] {
			t.Errorf("colour %s is not a BRAND.lock light token", hex)
		}
	}
}

func TestSVGIsDeterministic(t *testing.T) {
	w := orderFlow(t)
	uassert.Equal(t, DiagramSVG(w, Instance{}), DiagramSVG(w, Instance{}))
}

func TestRenderSVGIsMarkdownImage(t *testing.T) {
	md := RenderSVG(handshake(t), Instance{})
	uassert.True(t, strings.HasPrefix(md, "![state diagram](data:image/svg+xml;base64,"))
	uassert.True(t, strings.HasSuffix(md, ")"))
}

// TestSVGGoldenHandshake pins the whole picture for the handshake workflow
// after one accept: any layout or style change shows up here.
func TestSVGGoldenHandshake(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	in, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)
	got := DiagramSVG(w, in)
	if got != goldenHandshake {
		t.Errorf("golden mismatch, got:\n%s", got)
	}
}

const goldenHandshake = `<svg xmlns="http://www.w3.org/2000/svg" width="632" height="172" viewBox="-28 -28 632 172"><style>.e{fill:none;stroke:#5C5750;stroke-width:1.5}.e.last{stroke:#C77D2A;stroke-width:3}.h{fill:#5C5750;stroke:none}.h.last{fill:#C77D2A}.l{font-size:12px;fill:#5C5750;paint-order:stroke;stroke:#FBF8F2;stroke-width:4px;stroke-linejoin:round}.l.last{fill:#C77D2A;font-weight:600}.n{fill:#FFFFFF;stroke:#5C5750;stroke-width:1.5}.n.t{fill:none}.ring{fill:none;stroke:#8C8C00;stroke-width:3}.ring.review{stroke:#B26A00;stroke-dasharray:6 4}.s{font-size:14px;fill:#1C1A17}text{font-family:'Source Sans 3','Source Sans Pro',Helvetica,Arial,sans-serif;text-anchor:middle}</style><rect x="-28" y="-28" width="632" height="172" rx="0" ry="0" fill="#FBF8F2" stroke="#DDD6C8"/><path d="M138,20 L211,20" fill="none" class="e last"/><polygon points="211,20 200,25 200,15" fill="#5C5750" class="h last"/><text x="175" y="14" dx="0" dy="0" rotate="" fill="#5C5750" class="l last">accept</text><path d="M132,42 L224,74" fill="none" class="e"/><polygon points="224,74 212,75 216,66" fill="#5C5750" class="h"/><text x="181" y="53" dx="0" dy="0" rotate="" fill="#5C5750" class="l">reject</text><path d="M358,20 L438,20" fill="none" class="e"/><polygon points="438,20 427,25 427,15" fill="#5C5750" class="h"/><text x="398" y="14" dx="0" dy="0" rotate="" fill="#5C5750" class="l">complete</text><rect x="0" y="0" width="136" height="40" rx="6" ry="6" fill="none" class="n"/><text x="68" y="25" dx="0" dy="0" rotate="" fill="#1C1A17" class="s">Proposed</text><rect x="220" y="0" width="136" height="40" rx="6" ry="6" fill="none" class="n"/><rect x="214" y="-6" width="148" height="52" rx="10" ry="10" fill="none" class="ring cur"/><text x="288" y="25" dx="0" dy="0" rotate="" fill="#1C1A17" class="s">Accepted</text><rect x="440" y="0" width="136" height="40" rx="6" ry="6" fill="none" class="n"/><rect x="444" y="4" width="128" height="32" rx="3" ry="3" fill="none" class="n t"/><text x="508" y="25" dx="0" dy="0" rotate="" fill="#1C1A17" class="s">Done</text><rect x="220" y="76" width="136" height="40" rx="6" ry="6" fill="none" class="n"/><rect x="224" y="80" width="128" height="32" rx="3" ry="3" fill="none" class="n t"/><text x="288" y="101" dx="0" dy="0" rotate="" fill="#1C1A17" class="s">Rejected</text></svg>`

func TestRenderSVGWidthScalesOnlyTheSize(t *testing.T) {
	w := handshake(t)
	small := DiagramSVG(w, Instance{})
	uassert.True(t, strings.HasPrefix(small, `<svg xmlns="http://www.w3.org/2000/svg" width="632" height="172" viewBox="-28 -28 632 172">`), small)
	md := RenderSVGWidth(w, Instance{}, 1264)
	prefix := "![state diagram](data:image/svg+xml;base64,"
	urequire.True(t, strings.HasPrefix(md, prefix))
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSuffix(strings.TrimPrefix(md, prefix), ")"))
	urequire.NoError(t, err)
	big := string(raw)
	// Twice the size, same viewBox, same drawing.
	uassert.True(t, strings.HasPrefix(big, `<svg xmlns="http://www.w3.org/2000/svg" width="1264" height="344" viewBox="-28 -28 632 172">`), big)
	uassert.Equal(t, small[strings.Index(small, "<style>"):], big[strings.Index(big, "<style>"):])
}
