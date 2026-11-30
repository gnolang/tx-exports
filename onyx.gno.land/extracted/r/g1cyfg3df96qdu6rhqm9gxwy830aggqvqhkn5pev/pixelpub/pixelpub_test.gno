package pixelpub

import (
	"strings"
	"testing"
)

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1hy6zry03hg5d8le9s2w4fxme6236hkgd928dun"
)

func resetState() {
	rows = newRows()
	painters = make(map[string]*Painter)
	painterOrder = nil
	names = make(map[string]string)
	feed = nil
	toasts = nil
	archive = nil
	seasonNumber = 1
	seasonTheme = "Test season"
	actions = 0
	totalPaints = 0
	seasonPaints = 0
	totalToasts = 0
}

func TestPaintOne(t *testing.T) {
	resetState()
	if err := paintOne(alice, 3, 4, 2); err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	if rows[4].Colors[3] != 2 {
		t.Fatal("pixel color was not saved")
	}
	if rows[4].Owners[3] != alice {
		t.Fatal("pixel owner was not saved")
	}
	p := painters[alice]
	if p.Owned != 1 || p.Total != 1 || p.SeasonPaints != 1 {
		t.Fatal("painter stats are wrong")
	}
	if PixelAt(3, 4) != 2 || PixelAt(99, 0) != -1 {
		t.Fatal("PixelAt returned a wrong value")
	}
}

func TestRepaintMovesOwnership(t *testing.T) {
	resetState()
	paintOne(alice, 0, 0, 2)
	if err := paintOne(bob, 0, 0, 6); err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	if painters[alice].Owned != 0 {
		t.Fatal("alice should have lost the pixel")
	}
	if painters[bob].Owned != 1 {
		t.Fatal("bob should own the pixel")
	}
	if rows[0].Counts[0] != 2 {
		t.Fatal("pixel paint count should be 2")
	}
	// Alice repainting her own pixel in a new color keeps ownership at 1.
	paintOne(alice, 1, 1, 2)
	paintOne(alice, 1, 1, 3)
	if painters[alice].Owned != 1 {
		t.Fatal("repainting your own pixel must not double count")
	}
}

func TestNoChangeIsRejected(t *testing.T) {
	resetState()
	paintOne(alice, 5, 5, 4)
	if err := paintOne(alice, 5, 5, 4); err != errNoChange {
		t.Fatal("painting the same pixel the same color should fail")
	}
	if totalPaints != 1 {
		t.Fatal("a rejected paint must not be counted")
	}
}

func TestInvalidPixels(t *testing.T) {
	resetState()
	if paintOne(alice, -1, 0, 1) != errOutOfBounds {
		t.Fatal("expected out of bounds for x=-1")
	}
	if paintOne(alice, 0, 32, 1) != errOutOfBounds {
		t.Fatal("expected out of bounds for y=32")
	}
	if paintOne(alice, 0, 0, 9) != errBadColor {
		t.Fatal("expected bad color for 9")
	}
	if len(painterOrder) != 0 {
		t.Fatal("failed paints must not create painters")
	}
}

func TestParseBatch(t *testing.T) {
	ops, err := parseBatch(" 0,0,1; 1,0,2 ;2,0,3; ")
	if err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	if len(ops) != 3 || ops[2].X != 2 || ops[2].Color != 3 {
		t.Fatal("batch parsed wrong")
	}
	bad := []string{"", ";;", "1,2", "a,b,c", "1,2,3,4", "40,0,1", "0,0,12"}
	for _, in := range bad {
		if _, err := parseBatch(in); err == nil {
			t.Fatal("expected an error for input: " + in)
		}
	}
	big := []string{}
	for i := 0; i < MaxBatch+1; i++ {
		big = append(big, itoa(i%Width)+","+itoa(i/Width)+",1")
	}
	if _, err := parseBatch(strings.Join(big, ";")); err != errBatchTooBig {
		t.Fatal("expected batch too big")
	}
}

func TestPaintBatch(t *testing.T) {
	resetState()
	n, err := paintBatch(alice, "0,0,2;1,0,2;2,0,2")
	if err != nil || n != 3 {
		t.Fatal("expected 3 painted pixels")
	}
	n, err = paintBatch(alice, "0,0,2;1,0,5")
	if err != nil || n != 1 {
		t.Fatal("expected only 1 changed pixel")
	}
	if painters[alice].Owned != 3 {
		t.Fatal("alice should own 3 pixels")
	}
	if _, err := paintBatch(alice, "0,0,2"); err != errNoChange {
		t.Fatal("a batch with no change should fail")
	}
}

func TestToastIsSanitized(t *testing.T) {
	resetState()
	if err := addToast(alice, "  Cheers [click](http://evil) <b>hi</b> | done  "); err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	got := toasts[0].Text
	if strings.Contains(got, "[") || strings.Contains(got, "<") || strings.Contains(got, "|") || strings.Contains(got, "(") {
		t.Fatal("toast was not sanitized: " + got)
	}
	if addToast(alice, "   ") != errEmptyToast {
		t.Fatal("empty toast should fail")
	}
	long := strings.Repeat("a", 500)
	addToast(bob, long)
	if len(toasts[1].Text) != MaxToastLen {
		t.Fatal("toast should be cut to the max length")
	}
}

func TestSetName(t *testing.T) {
	resetState()
	if err := setName(alice, "PixelQueen"); err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	if setName(bob, "pixelqueen") != errNameTaken {
		t.Fatal("names must be unique, ignoring case")
	}
	if setName(bob, "no spaces") != errBadName || setName(bob, "ab") != errBadName {
		t.Fatal("invalid names must be rejected")
	}
	if err := setName(alice, "Queen2"); err != nil {
		t.Fatal("renaming should work")
	}
	if err := setName(bob, "PixelQueen"); err != nil {
		t.Fatal("old name should be free after a rename")
	}
	if displayName(alice) != "@Queen2" {
		t.Fatal("display name is wrong: " + displayName(alice))
	}
}

func TestSeasons(t *testing.T) {
	resetState()
	paintBatch(alice, "0,0,2;1,0,2;2,0,2")
	paintOne(bob, 5, 5, 6)
	if startSeason(bob, "Hacked") != errNotAdmin {
		t.Fatal("only the admin can open a season")
	}
	if err := startSeason(adminAddress, "Night sky"); err != nil {
		t.Fatal("unexpected error: " + err.Error())
	}
	if seasonNumber != 2 || seasonTheme != "Night sky" || len(archive) != 1 {
		t.Fatal("season was not opened")
	}
	if archive[0].Champion != alice || painters[alice].Crowns != 1 {
		t.Fatal("alice should be champion of season 1")
	}
	if archive[0].Canvas[0] != '2' || archive[0].Painters != 2 {
		t.Fatal("archived canvas is wrong")
	}
	if PixelAt(0, 0) != 0 || painters[alice].Owned != 0 || seasonPaints != 0 {
		t.Fatal("the new season should start empty")
	}
	if painters[alice].Total != 3 {
		t.Fatal("all-time stats must survive a new season")
	}
	if !strings.Contains(SeasonData(1), "Test season") || SeasonData(2) != "" {
		t.Fatal("SeasonData is wrong")
	}
}

func TestDataAPI(t *testing.T) {
	resetState()
	paintOne(alice, 1, 0, 7)
	setName(alice, "Ada")
	addToast(bob, "hello pub")
	canvas := CanvasData()
	if len(canvas) != Width*Height || canvas[1] != '7' {
		t.Fatal("CanvasData is wrong")
	}
	if PixelInfo(1, 0) != "7|"+alice+"|Ada|1" {
		t.Fatal("PixelInfo is wrong: " + PixelInfo(1, 0))
	}
	if !strings.HasPrefix(LeaderData(5), alice+"|Ada|1|1|1|") {
		t.Fatal("LeaderData is wrong: " + LeaderData(5))
	}
	if !strings.Contains(ToastData(5), "hello pub") {
		t.Fatal("ToastData is wrong")
	}
	if !strings.HasPrefix(FeedData(1), "3|"+bob) {
		t.Fatal("FeedData should list the newest event first: " + FeedData(1))
	}
	if !strings.HasPrefix(InfoData(), "1|Test season|3|1|1|1|1|32|32") {
		t.Fatal("InfoData is wrong: " + InfoData())
	}
	if PainterData("g1nobody") != "" {
		t.Fatal("unknown painters should return an empty string")
	}
}

func TestRanking(t *testing.T) {
	resetState()
	paintBatch(bob, "0,0,1")
	paintBatch(alice, "0,1,2;1,1,2;2,1,2")
	paintBatch("g1carol", "0,2,3;1,2,3")
	top := topPainters(2)
	if len(top) != 2 || top[0].Addr != alice || top[1].Addr != "g1carol" {
		t.Fatal("top painters are in the wrong order")
	}
	if rankOf(alice) != 1 || rankOf("g1carol") != 2 || rankOf(bob) != 3 || rankOf("g1nobody") != 0 {
		t.Fatal("rankOf is wrong")
	}
	if len(topPainters(10)) != 3 {
		t.Fatal("expected 3 painters")
	}
	if champion().Addr != alice {
		t.Fatal("alice should be the champion")
	}
}

func TestBadges(t *testing.T) {
	resetState()
	ops := []string{}
	for c := 0; c < NumColors; c++ {
		ops = append(ops, itoa(c)+",0,"+itoa(c))
	}
	paintBatch(alice, strings.Join(ops, ";"))
	icons := badgeIcons(painters[alice])
	if !strings.Contains(icons, "🎨") || !strings.Contains(icons, "🌈") {
		t.Fatal("expected First Stroke and Full Palette badges, got: " + icons)
	}
}

func TestRenderPages(t *testing.T) {
	resetState()
	paintOne(alice, 9, 9, 3)
	addToast(alice, "first round on me")
	startSeason(adminAddress, "Round two")
	paintOne(bob, 0, 0, 1)

	pages := map[string]string{
		"":                  "PixelPub",
		"zoom/1/1":          "Zone 1,1",
		"pixel/0/0":         "Pixel (0, 0)",
		"painter/" + alice:  "Badges",
		"painter/g1unknown": "has not visited",
		"leaderboard":       "Leaderboard",
		"seasons":           "Season 1",
		"season/1":          "Season 1",
		"season/9":          "404",
		"zoom/9/9":          "404",
		"nothing/here":      "404",
	}
	for path, want := range pages {
		got := Render(path)
		if !strings.Contains(got, want) {
			t.Fatal("Render(\"" + path + "\") should contain \"" + want + "\"")
		}
	}
	if !strings.Contains(Render(""), "data:image/svg+xml;utf8,") {
		t.Fatal("home page should show the SVG mural")
	}
}

// TestCrossingCalls checks the public entry points the way a wallet calls them.
func TestCrossingCalls(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(address(alice)))
	Paint(cross(cur), 2, 3, 5)
	PaintMany(cross(cur), "4,4,6;5,4,6")
	Toast(cross(cur), "cheers")
	SetName(cross(cur), "alice_paints")

	if rows[3].Colors[2] != 5 || rows[4].Colors[5] != 6 {
		t.Fatal("crossing paint calls did not change the canvas")
	}
	if rows[3].Owners[2] != alice {
		t.Fatal("the caller address should own the pixel, got: " + rows[3].Owners[2])
	}
	if painters[alice].Name != "alice_paints" || totalToasts != 1 {
		t.Fatal("crossing calls did not update the painter")
	}
}
