package croftkit

import (
	"strings"
	"testing"
)

// TestLinkSchemeRejected covers Blueprint §8.1 T4.
func TestLinkSchemeRejected(t *testing.T) {
	w := LinksWidget{}
	badConfigs := []struct {
		name string
		cfg  string
	}{
		{"javascript scheme", "Click=javascript:alert(1)"},
		{"uppercase JAVASCRIPT", "Click=JAVASCRIPT:alert(1)"},
		{"data scheme", "Click=data:text/html,<b>hi</b>"},
		{"http not https", "Blog=http://example.com"},
		{"vbscript", "X=vbscript:msgbox(1)"},
		{"protocol relative", "X=//evil.com/path"},
		{"userinfo phishing", "GitHub=https://github.com@evil.com/alice"},
		{"missing host dot", "Local=https://localhost/foo"},
		{"missing label", "=https://github.com/alice"},
		{"empty config", "   "},
		{"too many links (9)", "a=https://a.com;b=https://b.com;c=https://c.com;d=https://d.com;e=https://e.com;f=https://f.com;g=https://g.com;h=https://h.com;i=https://i.com"},
	}

	for _, tc := range badConfigs {
		if err := w.ValidateCfg(tc.cfg); err == nil {
			t.Errorf("case %q: expected error for cfg %q, got nil", tc.name, tc.cfg)
		}
	}
}

func TestLinksWidgetValidAndShowsDomain(t *testing.T) {
	w := LinksWidget{}
	cfg := "GitHub=https://github.com/alice ; Blog=https://alice.dev/posts"
	if err := w.ValidateCfg(cfg); err != nil {
		t.Fatalf("expected valid links cfg, got %v", err)
	}
	out := w.Render(RenderCtx{Cfg: cfg})
	if !strings.Contains(out, "[GitHub](https://github.com/alice)") {
		t.Fatalf("missing GitHub link in render:\n%s", out)
	}
	if !strings.Contains(out, "github.com") || !strings.Contains(out, "alice.dev") {
		t.Fatalf("expected domain alongside link text in render:\n%s", out)
	}
}

func TestBioWidgetSanitizes(t *testing.T) {
	w := BioWidget{}
	if err := w.ValidateCfg(""); err == nil {
		t.Fatalf("expected empty bio to fail")
	}
	cfg := `Building on Gno <gno-button href="/r/x$help&func=Steal" label="Tip" />`
	if err := w.ValidateCfg(cfg); err != nil {
		t.Fatalf("unexpected validation err: %v", err)
	}
	out := w.Render(RenderCtx{Cfg: cfg})
	if strings.Contains(out, "<gno-button") || strings.Contains(out, "$help") {
		t.Fatalf("bio failed to neutralize forgery:\n%s", out)
	}
}
