package croftkit

import (
	"strings"
	"testing"
)

func TestPageTypeTagsAndStarterTemplates(t *testing.T) {
	// Every starter template must parse cleanly and round-trip through Format.
	for _, pt := range AllPageTypes() {
		src := StarterTemplate(pt)
		spec, err := Parse(src)
		if err != nil {
			t.Fatalf("StarterTemplate(%q) failed Parse: %v", pt, err)
		}
		if spec.Type != pt {
			t.Errorf("StarterTemplate(%q) parsed type %q", pt, spec.Type)
		}
		rt, err := Parse(Format(spec))
		if err != nil {
			t.Fatalf("StarterTemplate(%q) failed round-trip Parse: %v", pt, err)
		}
		if rt.Type != spec.Type || rt.Title != spec.Title || len(rt.Tags) != len(spec.Tags) || len(rt.Slots) != len(spec.Slots) {
			t.Errorf("StarterTemplate(%q) round-trip mismatch: got %+v, want %+v", pt, rt, spec)
		}
	}

	// Reject invalid page type and invalid/excess tags.
	if _, err := Parse("title: X\ntype: unknown\n"); err == nil {
		t.Errorf("expected invalid type to fail Parse")
	}
	if _, err := Parse("title: X\ntags: a, b, c, d, e, f\n"); err == nil {
		t.Errorf("expected >5 tags (or 1-char tag) to fail Parse")
	}
	if _, err := Parse("title: X\ntags: go-1, go-2, go-3, go-4, go-5, go-6\n"); err == nil {
		t.Errorf("expected >MaxTags to fail Parse")
	}
	if _, err := Parse("title: X\ntags: Bad Tag!\n"); err == nil {
		t.Errorf("expected invalid tag chars to fail Parse")
	}
}

func TestPureWidgetsHappyPathAndSecurity(t *testing.T) {
	ctx := func(cfg string) RenderCtx {
		return RenderCtx{Handle: "alice", Theme: "ember", Cfg: cfg}
	}

	// 1. Hero
	hw := HeroWidget{}
	if err := hw.ValidateCfg("Launch :: Fast on-chain pages :: Docs=https://docs.gno.land"); err != nil {
		t.Fatalf("hero valid cfg failed: %v", err)
	}
	if err := hw.ValidateCfg("Launch :: Sub :: Bad=javascript:alert(1)"); err == nil {
		t.Errorf("hero should reject javascript: CTA")
	}
	hOut := hw.Render(ctx(`Hi <gno-button href="/r/x$help" /> :: Sub :: Docs=https://docs.gno.land`))
	if strings.Contains(hOut, "<gno-button") || strings.Contains(hOut, "$help") || !strings.Contains(hOut, "docs.gno.land") {
		t.Errorf("hero sanitization/domain failed:\n%s", hOut)
	}

	// 2. Showcase
	sw := ShowcaseWidget{}
	if err := sw.ValidateCfg("Croft=/r/nym-croft001/croft/v1 | live | Host realm ; Site=https://gno.land | docs | Main"); err != nil {
		t.Fatalf("showcase valid cfg failed: %v", err)
	}
	if err := sw.ValidateCfg("Evil=/r/nym-croft001/tipjar/v1$help&func=Tip | live | Trap"); err == nil {
		t.Errorf("showcase should reject $help in realm path")
	}
	if err := sw.ValidateCfg("Evil=javascript:alert(1) | live | Trap"); err == nil {
		t.Errorf("showcase should reject javascript: URL")
	}
	sOut := sw.Render(ctx("Croft=/r/nym-croft001/croft/v1 | live | Host realm"))
	if !strings.Contains(sOut, "[View work →](/r/nym-croft001/croft/v1)") || strings.Contains(sOut, "_(") || !strings.Contains(sOut, "`live`") {
		t.Errorf("showcase render unexpected:\n%s", sOut)
	}

	// 3. Roadmap
	rw := RoadmapWidget{}
	if err := rw.ValidateCfg("[done] M1 ; [active] E2 ; [planned] Mainnet"); err != nil {
		t.Fatalf("roadmap valid cfg failed: %v", err)
	}
	if err := rw.ValidateCfg("[bogus] Nope"); err == nil {
		t.Errorf("roadmap should reject unknown status")
	}
	rOut := rw.Render(ctx("[done] Shipped <gno-button /> ; [active] Now"))
	if strings.Contains(rOut, "<gno-button") || !strings.Contains(rOut, "**done:**") || !strings.Contains(rOut, "**active:**") || strings.Contains(rOut, "✅") {
		t.Errorf("roadmap render/sanitization (emojis off) unexpected:\n%s", rOut)
	}
	onCtx := ctx("[done] Shipped ; [active] Now")
	onCtx.WidgetEmojis = WidgetEmojisOn
	rOutOn := rw.Render(onCtx)
	if !strings.Contains(rOutOn, "✅") || !strings.Contains(rOutOn, "🚧") {
		t.Errorf("roadmap render (emojis on) unexpected:\n%s", rOutOn)
	}

	// 4. FAQ
	fw := FAQWidget{}
	if err := fw.ValidateCfg("What? :: On-chain pages. ; Free? :: Gas only."); err != nil {
		t.Fatalf("faq valid cfg failed: %v", err)
	}
	if err := fw.ValidateCfg("Missing delimiter"); err == nil {
		t.Errorf("faq should reject missing ::")
	}
	fOut := fw.Render(ctx(`Safe? :: Yes <gno-button href="/r/x$help" />`))
	if strings.Contains(fOut, "<gno-button") || strings.Contains(fOut, "$help") {
		t.Errorf("faq sanitization failed:\n%s", fOut)
	}

	// 5. Callout
	cw := CalloutWidget{}
	if err := cw.ValidateCfg("warning :: Check the source before signing."); err != nil {
		t.Fatalf("callout valid cfg failed: %v", err)
	}
	if err := cw.ValidateCfg("bogus :: Msg"); err == nil {
		t.Errorf("callout should reject unknown style")
	}
	cOut := cw.Render(ctx(`tip :: Hello <gno-button href="/r/x$help" />`))
	if strings.Contains(cOut, "<gno-button") || strings.Contains(cOut, "$help") || !strings.Contains(cOut, "> [!TIP]") {
		t.Errorf("callout render/sanitization unexpected:\n%s", cOut)
	}

	// 6. Code
	codew := CodeWidget{}
	if err := codew.ValidateCfg(`sh :: gno test ./...\necho done`); err != nil {
		t.Fatalf("code valid cfg failed: %v", err)
	}
	if err := codew.ValidateCfg("bad lang! :: x"); err == nil {
		t.Errorf("code should reject invalid language")
	}
	codeOut := codew.Render(ctx(`go :: fmt.Println("hi")\n// line 2`))
	if !strings.Contains(codeOut, "```go") || !strings.Contains(codeOut, "// line 2") {
		t.Errorf("code render unexpected:\n%s", codeOut)
	}

	// 7. Experience (two-column Working Experience || Awards & Highlights)
	ew := ExperienceWidget{}
	if err := ew.ValidateCfg("Lead Builder @ Croft (2025 - Present) ; Dev @ Gno (2023 - 2025) || Gnome Tavern Finalist (2026)"); err != nil {
		t.Fatalf("experience valid cfg failed: %v", err)
	}
	eOut := ew.Render(ctx(`Builder @ Croft (2025) || Award <gno-button href="/r/x$help" /> (2026)`))
	if !strings.Contains(eOut, "<gno-columns>") || !strings.Contains(eOut, "<gno-columns-sep />") || strings.Contains(eOut, "<gno-button") || strings.Contains(eOut, "$help") {
		t.Errorf("experience render/sanitization unexpected:\n%s", eOut)
	}

	// 8. Services
	svw := ServicesWidget{}
	if err := svw.ValidateCfg("Realm Architecture :: Interrealm v2 design. ; Audits :: Security reviews."); err != nil {
		t.Fatalf("services valid cfg failed: %v", err)
	}
	svOut := svw.Render(ctx(`Design :: Clean UI <gno-button href="/r/x$help" />`))
	if !strings.Contains(svOut, "### Highlights") || strings.Contains(svOut, "<gno-button") || strings.Contains(svOut, "$help") {
		t.Errorf("services render/sanitization unexpected:\n%s", svOut)
	}
}
