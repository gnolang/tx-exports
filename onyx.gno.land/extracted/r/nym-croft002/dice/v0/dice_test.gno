package dice

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v0"
	"gno.land/r/nym-croft001/croft/v0"
)

const deployerAddr = address("g12q0hsqt0pkmdmzrqjmmesqt0j4a6c6n2752gun")

func TestThirdPartyDiceRegisterRenderAndPromote(cur realm, t *testing.T) {
	testing.SetHeight(4200)
	Register(cross(cur))

	// Appears in Catalog at community tier
	if cat := croft.Catalog(); !strings.Contains(cat, "nym-croft002.roll [community]") {
		t.Fatalf("Catalog missing nym-croft002.roll at community tier:\n%s", cat)
	}

	// Page owner adds third-party widget via Croftfile
	alice := testutils.TestAddress("alice-dice")
	testing.SetRealm(testing.NewUserRealm(alice))
	croft.ApplyCroftfile(cross(cur), "title: Alice Dice\ntheme: ember\nwidget: nym-croft002.roll | d20\n")

	handle := croft.PageOf(alice.String())
	out := croft.Render(handle)
	if !strings.Contains(out, `<gno-foreign label="Community widget · gno.land/r/nym-croft002/dice/v0">`) {
		t.Fatalf("expected <gno-foreign> community wrapper:\n%s", out)
	}
	if !strings.Contains(out, "Block #4200 roll (d20)") {
		t.Fatalf("missing deterministic roll output:\n%s", out)
	}

	// Metrics reflects third-party registration
	met := croft.Render("metrics")
	if !strings.Contains(met, "nym-croft002.roll") {
		t.Fatalf("metrics missing third-party widget:\n%s", met)
	}

	// Admin promotes nym-croft002.roll to verified tier
	testing.SetRealm(testing.NewUserRealm(deployerAddr))
	croft.SetTier(cross(cur), "nym-croft002.roll", croftkit.TierVerified)
	if cat := croft.Catalog(); !strings.Contains(cat, "nym-croft002.roll [verified]") {
		t.Fatalf("expected verified tier after SetTier:\n%s", cat)
	}
}

func TestDiceCfgValidation(t *testing.T) {
	for _, good := range []string{"", "d6", "d12", "d20", "d100"} {
		if err := instance.ValidateCfg(good); err != nil {
			t.Errorf("expected valid cfg %q, got %v", good, err)
		}
	}
	for _, bad := range []string{"d7", "20", "roll"} {
		if err := instance.ValidateCfg(bad); err == nil {
			t.Errorf("expected invalid cfg %q to fail", bad)
		}
	}
}
