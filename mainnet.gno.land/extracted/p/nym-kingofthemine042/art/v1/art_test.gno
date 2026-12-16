package art

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestEveryNameHasArt(t *testing.T) {
	names := Names()
	if len(names) == 0 {
		t.Fatalf("no art")
	}
	for _, name := range names {
		url := DataURL(name)
		const prefix = "data:image/svg+xml;base64,"
		if !strings.HasPrefix(url, prefix) {
			t.Errorf("%s: not a base64 SVG data URL", name)
			continue
		}
		svg, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(url, prefix))
		if err != nil || !strings.HasPrefix(string(svg), "<svg") {
			t.Errorf("%s: does not decode to an SVG", name)
		}
	}
	if DataURL("nope") != "" {
		t.Errorf("unknown art should be empty")
	}
}

func TestRacesAndBuildingsAreDrawn(t *testing.T) {
	for _, name := range []string{
		"gnome-tinkerer", "goblin-raider", "dwarf-warden", "sprite-swarm",
		"burrow", "prospector", "mine-shaft", "crystal-forge", "strongbox",
		"rats", "raid", "ferret", "hide", "gem",
	} {
		if DataURL(name) == "" {
			t.Errorf("missing art: %s", name)
		}
	}
}
