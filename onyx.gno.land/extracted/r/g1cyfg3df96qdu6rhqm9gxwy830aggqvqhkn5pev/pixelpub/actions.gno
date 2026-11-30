package pixelpub

import (
	"chain"
	"strconv"
)

// Paint paints one pixel. x and y go from 0 to 31, color from 0 to 8:
// 0 white, 1 black, 2 red, 3 orange, 4 yellow, 5 green, 6 blue,
// 7 purple, 8 brown.
func Paint(cur realm, x, y, color int) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	if err := paintOne(caller, x, y, color); err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("PixelPainted",
		"painter", caller,
		"x", strconv.Itoa(x),
		"y", strconv.Itoa(y),
		"color", strconv.Itoa(color),
		"season", strconv.Itoa(seasonNumber),
	)
}

// PaintMany paints up to 64 pixels in one transaction.
// Format: "x,y,color;x,y,color" (example: "0,0,2;1,0,2;2,0,4").
func PaintMany(cur realm, pixels string) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	n, err := paintBatch(caller, pixels)
	if err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("PixelsPainted",
		"painter", caller,
		"count", strconv.Itoa(n),
		"season", strconv.Itoa(seasonNumber),
	)
}

// Toast raises a short public message (max 140 characters) at the bar.
func Toast(cur realm, message string) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	if err := addToast(caller, message); err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("Toast", "painter", caller)
}

// SetName picks a public nickname (3-20 letters, numbers, _ or -).
func SetName(cur realm, name string) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	if err := setName(caller, name); err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("NameSet", "painter", caller, "name", name)
}

// NewSeason (admin only) archives the current mural, crowns the painter
// holding the most pixels, and opens a fresh canvas with a new theme.
func NewSeason(cur realm, theme string) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	if err := startSeason(caller, theme); err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("SeasonOpened", "season", strconv.Itoa(seasonNumber))
}

// SetTheme (admin only) changes the theme of the current season.
func SetTheme(cur realm, theme string) {
	if !cur.IsCurrent() {
		panic("pixelpub: invalid realm context")
	}
	caller := string(cur.Previous().Address())
	if err := setTheme(caller, theme); err != nil {
		panic("pixelpub: " + err.Error())
	}
	chain.Emit("ThemeSet", "season", strconv.Itoa(seasonNumber))
}
