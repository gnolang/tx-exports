package nandloom

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	core "gno.land/r/g1jxrrf695x7r3h0wqvmkq2vyyqy39wjraxyph3j/nandloom/v2"
)

func TestStudioRendersLiveCrossRealmState(cur realm, t *testing.T) {
	seeder := testutils.TestAddress("seeder")
	testing.SetRealm(testing.NewUserRealm(seeder))
	for i := 0; i < 8; i++ {
		core.SeedReferenceChip(cross(cur), i)
	}

	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing hero/schematic SVG")
	}
	if strings.Contains(home, "[!TIP]") {
		t.Fatalf("home render should not contain legacy TIP alert box")
	}
	if !strings.Contains(home, "adder4_ref") {
		t.Fatalf("home render missing live cross-realm adder4_ref record")
	}

	chipPage := Render("chip/adder4_ref?in=111100001")
	if !strings.Contains(chipPage, "Live Schematic") || !strings.Contains(chipPage, "Pure-Gno Export") {
		t.Fatalf("chip page missing schematic or export section")
	}
	wavePage := Render("chip/adder4_ref?in=111100001&view=waveform")
	if !strings.Contains(wavePage, "Oscilloscope Waveform") {
		t.Fatalf("waveform view missing oscilloscope section")
	}

	if got := EvalChip("adder4_ref", "111100001"); got != "00001" {
		t.Fatalf("cross-realm EvalChip got %s, want 00001", got)
	}
}
