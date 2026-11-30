package intel

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetState() {
	entities = avl.NewTree()
	votes = avl.NewTree()
	totalEndorsements = 0
}

func assertPanics(t *testing.T, desc string, fn func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic for %s, but call succeeded", desc)
		}
	}()
	fn()
}

func TestRegisterAndUpdateByAuthor(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	target := testutils.TestAddress("faucet")

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, "Onyx Faucet", "Faucet", "Official Onyx testnet faucet")

	raw := entities.Get(target.String())
	if raw == nil {
		t.Fatalf("expected target %s to be registered", target.String())
	}
	ent := raw.(*Entity)
	if ent.Name != "Onyx Faucet" || ent.Category != "Faucet" || ent.Author != alice {
		t.Fatalf("unexpected entity state after register: %+v", ent)
	}
	if ent.Note != "Official Onyx testnet faucet" || ent.Endorsements != 0 || ent.Flags != 0 {
		t.Fatalf("unexpected entity metadata after register: %+v", ent)
	}

	RegisterLabel(cur, target, "Onyx Faucet v2", "Builder", "Updated maintainer note")
	raw2 := entities.Get(target.String())
	if raw2 == nil {
		t.Fatalf("expected target %s to remain registered", target.String())
	}
	ent2 := raw2.(*Entity)
	if ent2.Name != "Onyx Faucet v2" || ent2.Category != "Builder" || ent2.Note != "Updated maintainer note" {
		t.Fatalf("expected author update to persist, got %+v", ent2)
	}
	if ent2.Author != alice {
		t.Fatalf("expected author to stay %s, got %s", alice.String(), ent2.Author.String())
	}
}

func TestRejectUnauthorizedUpdate(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	target := testutils.TestAddress("validator1")

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, "Onyx Validator", "Validator", "Genesis validator node")

	testing.SetOriginCaller(bob)
	assertPanics(t, "unauthorized update by non-author", func() {
		RegisterLabel(cur, target, "Hijacked Label", "Risk", "Unauthorized overwrite")
	})

	raw := entities.Get(target.String())
	if raw == nil {
		t.Fatalf("entity disappeared after rejected update")
	}
	ent := raw.(*Entity)
	if ent.Name != "Onyx Validator" || ent.Category != "Validator" || ent.Author != alice {
		t.Fatalf("entity was modified by unauthorized caller: %+v", ent)
	}
}

func TestValidationRejectsInvalidInputs(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	target := testutils.TestAddress("builder1")
	testing.SetOriginCaller(alice)

	for _, cat := range validCategories {
		if !IsValidCategory(cat) {
			t.Fatalf("expected %q to be valid category", cat)
		}
		if !strings.HasPrefix(CategoryColor(cat), "#") {
			t.Fatalf("expected hex color for category %q, got %q", cat, CategoryColor(cat))
		}
	}
	if IsValidCategory("InvalidCategory") || IsValidCategory("") {
		t.Fatalf("expected unknown/empty category to be invalid")
	}

	assertPanics(t, "invalid target address", func() {
		RegisterLabel(cur, address("not-an-address"), "Bad", "Other", "")
	})
	assertPanics(t, "empty name", func() {
		RegisterLabel(cur, target, "   ", "Builder", "note")
	})
	assertPanics(t, "oversized name", func() {
		RegisterLabel(cur, target, strings.Repeat("a", 41), "Builder", "note")
	})
	assertPanics(t, "invalid category", func() {
		RegisterLabel(cur, target, "Builder", "Unknown", "note")
	})
	assertPanics(t, "oversized note", func() {
		RegisterLabel(cur, target, "Builder", "Builder", strings.Repeat("x", 201))
	})
}

func TestEndorseAndFlagOncePerCaller(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	target := testutils.TestAddress("dex1")

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, "Main DEX", "DEX", "Primary swap pool")

	testing.SetOriginCaller(bob)
	Endorse(cur, target)
	assertPanics(t, "duplicate endorse", func() {
		Endorse(cur, target)
	})
	assertPanics(t, "flag after endorse", func() {
		Flag(cur, target)
	})

	testing.SetOriginCaller(carol)
	Flag(cur, target)
	assertPanics(t, "duplicate flag", func() {
		Flag(cur, target)
	})

	ent := entities.Get(target.String()).(*Entity)
	if ent.Endorsements != 1 || ent.Flags != 1 || totalEndorsements != 1 {
		t.Fatalf("unexpected vote counts: endorsements=%d flags=%d total=%d", ent.Endorsements, ent.Flags, totalEndorsements)
	}
}

func TestJSONAndRenderOutputs(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	target := testutils.TestAddress("dao1")
	unlabeled := testutils.TestAddress("unlabeled1")

	if got := GetLabelJSON(target.String()); got != "{}" {
		t.Fatalf("expected empty JSON object for missing address, got %s", got)
	}
	if got := ListLabelsJSON(0, 10); got != "[]" {
		t.Fatalf("expected empty JSON array, got %s", got)
	}

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, `Treasury "Alpha"`, "DAO", "Core multisig\nverified")

	jsonStr := GetLabelJSON(target.String())
	if !strings.Contains(jsonStr, `\"Alpha\"`) || !strings.Contains(jsonStr, `\nverified`) {
		t.Fatalf("expected escaped JSON output, got %s", jsonStr)
	}

	listStr := ListLabelsJSON(0, 10)
	if !strings.HasPrefix(listStr, "[{") || !strings.HasSuffix(listStr, "}]") {
		t.Fatalf("unexpected list JSON: %s", listStr)
	}

	home := Render("")
	if !strings.Contains(home, "Sightline On-Chain Intel") || !strings.Contains(home, "data:image/svg+xml;utf8,") {
		t.Fatalf("unexpected home render output")
	}

	prof := Render(target.String())
	if !strings.Contains(prof, "Address Profile") || !strings.Contains(prof, "DAO") {
		t.Fatalf("unexpected labeled profile render output")
	}

	unlabeledProf := Render(unlabeled.String())
	if !strings.Contains(unlabeledProf, "Unlabeled Address") {
		t.Fatalf("expected unlabeled profile status")
	}

	notFound := Render("bad-route")
	if !strings.Contains(notFound, "Unknown route") {
		t.Fatalf("expected not found output")
	}
}