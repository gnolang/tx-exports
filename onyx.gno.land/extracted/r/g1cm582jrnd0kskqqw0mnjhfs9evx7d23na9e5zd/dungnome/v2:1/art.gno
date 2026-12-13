package dungnome

// Pixel art. Every image is turned into a data URI once (at init, or when a
// floor registers) and stored as a string, so Render never rebuilds an SVG.

import (
	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/pixel/v2"
)

// The gnome. r = hat, h = hat brim, f = face, k = eyes, w = beard,
// b = tunic, n = boots, s = star, a = goggles, g = crown, c = cape.
var gnomeBase = pixel.Sprite{
	".......rr.......",
	"......rrrr......",
	".....rrrrrr.....",
	"....rrrrrrrr....",
	"...rrrrrrrrrr...",
	"...hhhhhhhhhh...",
	"....ffkffkff....",
	"....ffffffff....",
	"...wwwffffwww...",
	"...wwwwwwwwww...",
	"..bbwwwwwwwwbb..",
	"..bbbwwwwwwbbb..",
	"..bbbbwwwwbbbb..",
	"...bbbbbbbbbb...",
	"....nn....nn....",
	"...nnn....nnn...",
}

var gnomeChampion = pixel.Sprite{
	".......ss.......",
	"......srrs......",
	".....rrrrrr.....",
	"....rrrrrrrr....",
	"...rrrrrrrrrr...",
	"...hhhhhhhhhh...",
	"....ffkffkff....",
	"....ffffffff....",
	"...wwwffffwww...",
	"...wwwwwwwwww...",
	"..bbwwwwwwwwbb..",
	"..bbbwwwwwwbbb..",
	"..bbbbwwwwbbbb..",
	"...bbbbbbbbbb...",
	"....nn....nn....",
	"...nnn....nnn...",
}

// Level 5: brass goggles on the hat brim.
var gnomeArtificer = pixel.Sprite{
	".......rr.......",
	"......rrrr......",
	".....rrrrrr.....",
	"....rrrrrrrr....",
	"...rrrrrrrrrr...",
	"...hhaahhaahh...",
	"....ffkffkff....",
	"....ffffffff....",
	"...wwwffffwww...",
	"...wwwwwwwwww...",
	"..bbwwwwwwwwbb..",
	"..bbbwwwwwwbbb..",
	"..bbbbwwwwbbbb..",
	"...bbbbbbbbbb...",
	"....nn....nn....",
	"...nnn....nnn...",
}

// Level 7: a crown and a cape.
var gnomeMaster = pixel.Sprite{
	"....g.g..g.g....",
	"....gggggggg....",
	"....rrrrrrrr....",
	"...rrrrrrrrrr...",
	"...rrrrrrrrrr...",
	"...hhhhhhhhhh...",
	"....ffkffkff....",
	"....ffffffff....",
	"...wwwffffwww...",
	"..cwwwwwwwwwwc..",
	".cbbwwwwwwwwbbc.",
	".cbbbwwwwwwbbbc.",
	".cbbbbwwwwbbbbc.",
	".ccbbbbbbbbbbcc.",
	"....nn....nn....",
	"...nnn....nnn...",
}

var levelNames = []string{"Apprentice", "Delver", "Rune Keeper", "Warden", "Artificer", "Champion", "Tower Master"}

func gnomePalette(hat, brim, tunic string) pixel.Palette {
	return pixel.Palette{
		'r': hat, 'h': brim, 'b': tunic, 's': "#fff6a0",
		'f': "#ffcd75", 'k': "#1a1c2c", 'w': "#f4f4f4", 'n': "#333c57",
		'a': "#41a6f6", 'g': "#ffcd75", 'c': "#b13e53",
	}
}

// Hat and tunic colors change with each level.
var levelPalettes = []pixel.Palette{
	gnomePalette("#7a4a2a", "#4a2a1a", "#566c86"), // 1 Apprentice: brown hat
	gnomePalette("#b13e53", "#5d275d", "#3b5dc9"), // 2 Delver: red hat
	gnomePalette("#38b764", "#257179", "#29366f"), // 3 Rune Keeper: green hat
	gnomePalette("#5d275d", "#1a1c2c", "#b13e53"), // 4 Warden: purple hat
	gnomePalette("#ef7d57", "#7a4a2a", "#257179"), // 5 Artificer: ember hat and goggles
	gnomePalette("#ffcd75", "#ef7d57", "#5d275d"), // 6 Champion: gold hat and star
	gnomePalette("#5d275d", "#ffcd75", "#29366f"), // 7 Tower Master: crown and cape
}

// levelSprites picks the sprite for each level (index = level-1).
var levelSprites = []pixel.Sprite{
	gnomeBase, gnomeBase, gnomeBase, gnomeBase, gnomeArtificer, gnomeChampion, gnomeMaster,
}

var lockSprite = pixel.Sprite{
	"..kkkk..",
	".k....k.",
	".k....k.",
	"gggggggg",
	"gggkkggg",
	"gggkkggg",
	"gggggggg",
	"gggggggg",
}

var lockPalette = pixel.Palette{'k': "#333c57", 'g': "#566c86"}

// The familiar: a small owl that sits on the hero card once an AI agent is
// accepted. o = body, e = eyes, k = pupils, y = beak, f = feet.
var familiarSprite = pixel.Sprite{
	"..o......o..",
	"..oo....oo..",
	"..oooooooo..",
	".oeeooooeeo.",
	".oekoyyoeko.",
	".oeeooooeeo.",
	".oooooooooo.",
	".oowwwwwwoo.",
	"..owwwwwwo..",
	"..oowwwwoo..",
	"...oooooo...",
	"....f..f....",
}

var familiarPalette = pixel.Palette{
	'o': "#7a4a2a", 'e': "#f4f4f4", 'k': "#1a1c2c", 'y': "#ffcd75",
	'w': "#c7a07a", 'f': "#ef7d57",
}

// A plain badge for floors that do not bring their own.
var defaultBadge = []string{
	"..gggggg..",
	".gyyyyyyg.",
	"gyyggggyyg",
	"gygyyyygyg",
	"gygyyyygyg",
	"gyyggggyyg",
	".gyyyyyyg.",
	"..gggggg..",
}

// The art is drawn when it is read (Render and the read API are free
// queries), not stored: init stays cheap and the realm keeps no copies.

// heroImgs returns one gnome sprite per level; index = level-1.
func heroImgs() []string {
	out := make([]string, len(levelPalettes))
	for i := range out {
		out[i] = heroImg(i + 1)
	}
	return out
}

// heroImg draws the gnome of a level (1-based, clamped).
func heroImg(level int) string {
	if level < 1 {
		level = 1
	}
	if level > len(levelPalettes) {
		level = len(levelPalettes)
	}
	return pixel.DataURI(pixel.SVG(levelSprites[level-1], levelPalettes[level-1], 8))
}

func lockImg() string     { return pixel.DataURI(pixel.SVG(lockSprite, lockPalette, 5)) }
func familiarImg() string { return pixel.DataURI(pixel.SVG(familiarSprite, familiarPalette, 6)) }

// badgeURI draws a badge with the shared floorkit palette.
func badgeURI(rows []string) string {
	if len(rows) == 0 {
		rows = defaultBadge
	}
	return pixel.DataURI(pixel.SVG(pixel.Sprite(rows), badgePalette(), 5))
}

// badgePalette copies floorkit.BadgePalette entry by entry: converting a map
// stored by another package straight to pixel.Palette is refused by the VM.
func badgePalette() pixel.Palette {
	p := pixel.Palette{}
	for c, color := range floorkit.BadgePalette {
		p[c] = color
	}
	return p
}

func heroImage(level int) string {
	if level < 1 {
		level = 1
	}
	if level > len(levelNames) {
		level = len(levelNames)
	}
	return "![" + levelNames[level-1] + "](" + heroImg(level) + ")"
}

func badgeImage(f *floor) string { return "![" + f.info.ID + " badge](" + badgeURI(f.info.Badge) + ")" }
func lockImage() string          { return "![locked](" + lockImg() + ")" }
func familiarImage() string      { return "![familiar](" + familiarImg() + ")" }
