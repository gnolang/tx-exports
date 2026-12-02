package moonshineboard2

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma/launcher"
)

func TestFmtDec(t *testing.T) {
	if fmtDec(0, 1000000) != "0" {
		t.Fatalf("fmtDec(0) = %s", fmtDec(0, 1000000))
	}
	if fmtDec(37524503, 1000000000) != "0.037524503" {
		t.Fatalf("fmtDec price = %s", fmtDec(37524503, 1000000000))
	}
	if fmtDec(37500000, 1000000000) != "0.0375" {
		t.Fatalf("fmtDec opening = %s", fmtDec(37500000, 1000000000))
	}
	if fmtDec(101000000, 1000000) != "101" {
		t.Fatalf("fmtDec whole = %s", fmtDec(101000000, 1000000))
	}
	if fmtDec(9800, 1000000) != "0.0098" {
		t.Fatalf("fmtDec reserve = %s", fmtDec(9800, 1000000))
	}
}

func TestEscCell(t *testing.T) {
	got := escCell("a|b[c]d`e`\nnewline")
	want := "a\\|b\\[c\\]d\\`e\\` newline"
	if got != want {
		t.Fatalf("escCell = %q, want %q", got, want)
	}
	if escCell("plain") != "plain" {
		t.Fatalf("escCell changed plain text")
	}
}

func TestRenderEmpty(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "# Moonshine") {
		t.Fatalf("missing title, got: %s", out)
	}
	if !strings.Contains(out, "No tokens yet") {
		t.Fatalf("missing empty note, got: %s", out)
	}
}

func TestRenderWithToken(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	testing.SetOriginCaller(creator)
	id := launcher.Create(cross(cur), "Moon", "MOON", "first brew", "")
	out := Render("")
	if !strings.Contains(out, "| MOON | gno.land/r/g1xqkskhu47t8u8kwmsmqym9epnrhcj9d202rzma/launcher.MOON.0000001 | Moon | 0 | 0 | 0.0375 | live |") {
		t.Fatalf("missing token row, got: %s", out)
	}
	detail := Render("token/" + id)
	if !strings.Contains(detail, "| Name | Moon |") {
		t.Fatalf("detail name missing, got: %s", detail)
	}
	if !strings.Contains(detail, "| Description | first brew |") {
		t.Fatalf("detail description missing, got: %s", detail)
	}
	if !strings.Contains(detail, "| Price | 0.0375 WUGNOT |") {
		t.Fatalf("detail price missing, got: %s", detail)
	}
	if !strings.Contains(detail, "| Creator | "+creator.String()+" |") {
		t.Fatalf("detail creator missing, got: %s", detail)
	}
}

func TestRenderUnknownToken(t *testing.T) {
	out := Render("token/no-such-token")
	if !strings.Contains(out, "Unknown token") {
		t.Fatalf("expected unknown token, got: %s", out)
	}
}

func TestRenderHelp(t *testing.T) {
	out := Render("help")
	if !strings.Contains(out, "token/<id>") {
		t.Fatalf("missing help paths, got: %s", out)
	}
}

func TestRenderUnknown(t *testing.T) {
	out := Render("bogus/path")
	if !strings.Contains(out, "Unknown path") {
		t.Fatalf("expected unknown path, got: %s", out)
	}
}
