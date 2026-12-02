package sightline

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
	totalFlags = 0
	totalNotes = 0
	recentActivity = nil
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

	if !IsRegistered(target) || GetCategory(target) != "Faucet" {
		t.Fatalf("expected target to be registered with category Faucet")
	}

	RegisterLabel(cur, target, "Onyx Faucet v2", "Builder", "Updated maintainer note")
	if GetCategory(target) != "Builder" {
		t.Fatalf("expected updated category Builder, got %s", GetCategory(target))
	}
	if len(recentActivity) != 2 || recentActivity[0].Kind != "LABEL" || recentActivity[1].Kind != "UPDATE" {
		t.Fatalf("expected LABEL and UPDATE activity events, got %d", len(recentActivity))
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
		RegisterLabel(cur, target, "Hijacked", "Risk", "Unauthorized overwrite")
	})

	if GetCategory(target) != "Validator" {
		t.Fatalf("unauthorized update modified entity")
	}
}

func TestValidationRejectsInvalidInputs(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	target := testutils.TestAddress("builder1")
	testing.SetOriginCaller(alice)

	assertPanics(t, "invalid target address", func() {
		RegisterLabel(cur, address("bad-addr"), "Bad", "Other", "")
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

func TestTrustScoreSparklineAndComposability(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")
	target := testutils.TestAddress("dex1")
	risky := testutils.TestAddress("scam1")

	if TrustStatus(target) != "Unlabeled" || IsRisky(target) {
		t.Fatalf("expected unlabeled target to not be risky")
	}

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, "Main DEX", "DEX", "Primary swap pool")
	RegisterLabel(cur, risky, "Phishing Drainer", "Risk", "Known spoof contract")

	if !IsRisky(risky) || TrustStatus(risky) != "High Risk" {
		t.Fatalf("expected Risk category address to be flagged as High Risk")
	}

	testing.SetOriginCaller(bob)
	Endorse(cur, target)
	assertPanics(t, "duplicate endorse", func() {
		Endorse(cur, target)
	})
	assertPanics(t, "flag after endorse", func() {
		Flag(cur, target)
	})

	testing.SetOriginCaller(carol)
	Endorse(cur, target)
	if TrustScore(target) != 2 || TrustStatus(target) != "Verified" {
		t.Fatalf("expected Verified status with score 2, got %s (%d)", TrustStatus(target), TrustScore(target))
	}

	testing.SetOriginCaller(dave)
	Flag(cur, target)
	if TrustScore(target) != 0 || TrustStatus(target) != "Neutral" {
		t.Fatalf("expected Neutral status with score 0 after flag, got %s (%d)", TrustStatus(target), TrustScore(target))
	}

	ent := entities.Get(target.String()).(*Entity)
	if len(ent.TrustHistory) != 5 {
		t.Fatalf("expected 5 trust history points, got %d", len(ent.TrustHistory))
	}
}

func TestAddIntelNoteAndActivity(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	target := testutils.TestAddress("dao1")

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, target, "Core DAO", "DAO", "Governance treasury")

	testing.SetOriginCaller(bob)
	AddIntelNote(cur, target, "Verified multisig signers match governance proposal #12")
	assertPanics(t, "empty intel note", func() {
		AddIntelNote(cur, target, "   ")
	})

	ent := entities.Get(target.String()).(*Entity)
	if len(ent.Notes) != 1 || totalNotes != 1 {
		t.Fatalf("expected 1 intel note, got %d (total %d)", len(ent.Notes), totalNotes)
	}
}

func TestRenderFilteringSortingProfileAndJSON(cur realm, t *testing.T) {
	resetState()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	builder := testutils.TestAddress("builder1")
	dao := testutils.TestAddress("dao1")
	unlabeled := testutils.TestAddress("unlabeled1")

	testing.SetOriginCaller(alice)
	RegisterLabel(cur, builder, `Sightline "Core"`, "Builder", "Main dev\nverified")
	RegisterLabel(cur, dao, "Onyx DAO", "DAO", "Community treasury")

	testing.SetOriginCaller(bob)
	Endorse(cur, builder)
	Flag(cur, dao)
	AddIntelNote(cur, builder, "Deployed svgkit and sightline on Onyx")

	jsonStr := GetLabelJSON(builder.String())
	if !strings.Contains(jsonStr, `\"Core\"`) || !strings.Contains(jsonStr, `"trustScore":1`) || !strings.Contains(jsonStr, `"noteCount":1`) {
		t.Fatalf("unexpected JSON output: %s", jsonStr)
	}

	listStr := ListLabelsJSON(0, 10)
	if !strings.HasPrefix(listStr, "[{") || !strings.HasSuffix(listStr, "}]") {
		t.Fatalf("unexpected list JSON: %s", listStr)
	}

	home := Render("")
	if !strings.Contains(home, "Sightline On-Chain Intel") || !strings.Contains(home, "Recent Intel Activity") {
		t.Fatalf("home render missing expected sections")
	}

	filtered := strings.Split(Render("?cat=Builder&sort=top"), "## Recent Intel Activity")[0]
	if !strings.Contains(filtered, "Sightline") || strings.Contains(filtered, "Onyx DAO") {
		t.Fatalf("category filter did not filter table properly")
	}

	flaggedView := Render("?sort=flagged")
	if !strings.Contains(flaggedView, "Onyx DAO") {
		t.Fatalf("flagged sort view missing flagged entity")
	}

	prof := Render(builder.String())
	if !strings.Contains(prof, "Trust Score Trend") || !strings.Contains(prof, "gnoscan.io/account/") || !strings.Contains(prof, "Deployed svgkit and sightline on Onyx") {
		t.Fatalf("profile render missing sparkline, gnoscan link, or community notes")
	}

	unlabeledProf := Render(unlabeled.String())
	if !strings.Contains(unlabeledProf, "Unlabeled Address") || !strings.Contains(unlabeledProf, "gnoscan.io/account/") {
		t.Fatalf("unlabeled profile missing status or gnoscan link")
	}

	notFound := Render("bad-route")
	if !strings.Contains(notFound, "Unknown route") {
		t.Fatalf("expected not found output")
	}
}