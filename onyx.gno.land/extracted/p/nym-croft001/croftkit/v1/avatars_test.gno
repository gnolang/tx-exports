package croftkit

import (
	"strings"
	"testing"
)

func TestAvatarPresetsAndResolve(t *testing.T) {
	if len(MaleAvatarPresets()) != 5 || len(FemaleAvatarPresets()) != 5 || len(AvatarPresets()) != 10 {
		t.Fatalf("expected 5 male + 5 female = 10 avatar presets")
	}

	for _, id := range append(AvatarPresets(), "default") {
		if !IsAvatarPreset(id) {
			t.Fatalf("expected %q to be valid preset", id)
		}
		got, err := ResolveAvatarURL(id)
		if err != nil {
			t.Fatalf("ResolveAvatarURL(%q) failed: %v", id, err)
		}
		if !strings.HasPrefix(got, AssetBaseURL+"/avatars/") || !strings.HasSuffix(got, "/"+id+".png") {
			t.Fatalf("unexpected resolved URL for %q: %q", id, got)
		}
	}

	// Empty input is allowed (unset).
	if got, err := ResolveAvatarURL(""); err != nil || got != "" {
		t.Fatalf("expected empty avatar to return empty, got (%q, %v)", got, err)
	}

	// Custom https:// URL is allowed.
	custom := "https://example.com/pfp.png"
	if got, err := ResolveAvatarURL(custom); err != nil || got != custom {
		t.Fatalf("expected custom https URL to pass, got (%q, %v)", got, err)
	}

	// Dangerous schemes and unknown presets must fail.
	bad := []string{
		"javascript:alert(1)",
		"data:image/png;base64,AAAA",
		"http://example.com/pfp.png",
		"man-99",
		"not-a-url",
	}
	for _, b := range bad {
		if _, err := ResolveAvatarURL(b); err == nil {
			t.Fatalf("expected ResolveAvatarURL(%q) to fail", b)
		}
	}
}

func TestCroftfileAvatarAndCoverRoundTrip(t *testing.T) {
	src := `title: Builders Guild
type: community
tags: dao, gno
avatar: man-3
cover: https://example.com/banner.png
theme: moss
widget: feed
`
	spec, err := Parse(src)
	if err != nil {
		t.Fatalf("Parse failed: %v", err)
	}
	if spec.Avatar != PresetAvatarURL("man-3") {
		t.Fatalf("expected resolved man-3 avatar URL, got %q", spec.Avatar)
	}
	if spec.Cover != "https://example.com/banner.png" {
		t.Fatalf("expected cover URL, got %q", spec.Cover)
	}

	formatted := Format(spec)
	spec2, err := Parse(formatted)
	if err != nil {
		t.Fatalf("round-trip Parse(Format) failed: %v\n%s", err, formatted)
	}
	if spec2.Avatar != spec.Avatar || spec2.Cover != spec.Cover {
		t.Fatalf("avatar/cover did not round-trip: %+v vs %+v", spec2, spec)
	}

	// Bad cover scheme must fail Parse.
	if _, err := Parse("title: Bad\ncover: javascript:alert(1)\n"); err == nil {
		t.Fatalf("expected javascript: cover to fail Parse")
	}
}
