package proofly4

import (
	"strings"
	"testing"
)

func TestFmtGnot(t *testing.T) {
	if fmtGnot(0) != "0" {
		t.Fatalf("fmtGnot(0) = %s", fmtGnot(0))
	}
	if fmtGnot(1) != "0.000001" {
		t.Fatalf("fmtGnot(1) = %s", fmtGnot(1))
	}
	if fmtGnot(200000) != "0.2" {
		t.Fatalf("fmtGnot(200000) = %s", fmtGnot(200000))
	}
	if fmtGnot(1000000) != "1" {
		t.Fatalf("fmtGnot(1000000) = %s", fmtGnot(1000000))
	}
	if fmtGnot(101000000) != "101" {
		t.Fatalf("fmtGnot(101000000) = %s", fmtGnot(101000000))
	}
	if fmtGnot(100500000) != "100.5" {
		t.Fatalf("fmtGnot(100500000) = %s", fmtGnot(100500000))
	}
	if fmtGnot(100000001) != "100.000001" {
		t.Fatalf("fmtGnot(100000001) = %s", fmtGnot(100000001))
	}
}

func TestCampaignStatus(t *testing.T) {
	if campaignStatus(true, 1000, 2000) != "Drawn" {
		t.Fatalf("drawn status wrong")
	}
	if campaignStatus(false, 1000, 2000) != "Ended, awaiting draw" {
		t.Fatalf("ended status wrong")
	}
	if campaignStatus(false, 9999999999, 2000) != "Open" {
		t.Fatalf("open status wrong")
	}
}

func TestCampaignRow(t *testing.T) {
	row := campaignRow("test-c1", 101000000, 800000, 2, 1, 0, false, 9999999999, 2000)
	want := "| test-c1 | 101 | 0.8 | 2 | 1 | 0 | Open |\n"
	if row != want {
		t.Fatalf("campaignRow = %q, want %q", row, want)
	}
	drawn := campaignRow("test-c2", 5000000, 1600000, 2, 2, 1, true, 1000, 2000)
	wantDrawn := "| test-c2 | 5 | 1.6 | 2 | 2 | 1 | Drawn |\n"
	if drawn != wantDrawn {
		t.Fatalf("campaignRow drawn = %q, want %q", drawn, wantDrawn)
	}
}

func TestRenderEmpty(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "# Proofly") {
		t.Fatalf("missing title, got: %s", out)
	}
	if !strings.Contains(out, "No campaigns yet") {
		t.Fatalf("missing empty note, got: %s", out)
	}
	if !strings.Contains(out, "1 GNOT raffle fee") {
		t.Fatalf("missing how-it-works, got: %s", out)
	}
}

func TestRenderUnknownCampaign(t *testing.T) {
	out := Render("campaign/nope")
	if !strings.Contains(out, "Unknown campaign") {
		t.Fatalf("expected unknown campaign, got: %s", out)
	}
}

func TestRenderNoStake(t *testing.T) {
	out := Render("stake/g1alice00000000000000000000000000000000000")
	if !strings.Contains(out, "No active stake") {
		t.Fatalf("expected no active stake, got: %s", out)
	}
}

func TestRenderHelp(t *testing.T) {
	out := Render("help")
	if !strings.Contains(out, "campaign/<id>") {
		t.Fatalf("missing help paths, got: %s", out)
	}
}

func TestRenderUnknown(t *testing.T) {
	out := Render("bogus/path")
	if !strings.Contains(out, "Unknown path") {
		t.Fatalf("expected unknown path, got: %s", out)
	}
}
