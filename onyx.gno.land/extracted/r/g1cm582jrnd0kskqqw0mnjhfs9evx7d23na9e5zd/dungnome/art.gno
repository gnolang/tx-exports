package dungnome

// Pixel art (task 4.5). Sprite digambar dengan package pixel lalu dijadikan
// data URI SEKALI saat init (disimpan sebagai string), supaya Render tidak
// menghitung ulang SVG di setiap kunjungan halaman.

import "gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/pixel"

// Gnome dasar. r = topi, h = pinggir topi, f = wajah, k = mata,
// w = janggut, b = baju, n = sepatu, s = bintang (hanya level 5).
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

// Warna topi & baju berubah tiap level: Apprentice → Champion.
var levelNames = []string{"Apprentice", "Delver", "Rune Keeper", "Warden", "Champion"}

func gnomePalette(hat, brim, tunic string) pixel.Palette {
	return pixel.Palette{
		'r': hat, 'h': brim, 'b': tunic, 's': "#fff6a0",
		'f': "#ffcd75", 'k': "#1a1c2c", 'w': "#f4f4f4", 'n': "#333c57",
	}
}

var levelPalettes = []pixel.Palette{
	gnomePalette("#7a4a2a", "#4a2a1a", "#566c86"), // 1 Apprentice: topi cokelat
	gnomePalette("#b13e53", "#5d275d", "#3b5dc9"), // 2 Delver: topi merah
	gnomePalette("#38b764", "#257179", "#29366f"), // 3 Rune Keeper: topi hijau
	gnomePalette("#5d275d", "#1a1c2c", "#b13e53"), // 4 Warden: topi ungu
	gnomePalette("#ffcd75", "#ef7d57", "#5d275d"), // 5 Champion: topi emas + bintang
}

// Badge tiap lantai (10x8).
var badgeSprites = []pixel.Sprite{
	{ // F1: gelembung sapaan
		".xxxxxxxx.",
		"xwwwwwwwwx",
		"xwkwwkwwkx",
		"xwwwwwwwwx",
		".xxxxxxxx.",
		"..xx......",
		".xx.......",
		"xx........",
	},
	{ // F2: gulungan
		"pppppppppp",
		"pyyyyyyyyp",
		".ykkkkkky.",
		".yyyyyyyy.",
		".ykkkkyyy.",
		".yyyyyyyy.",
		"pyyyyyyyyp",
		"pppppppppp",
	},
	{ // F3: peti
		".bbbbbbbb.",
		"bnnnnnnnnb",
		"bnnnnnnnnb",
		"bbbbggbbbb",
		"bnnnggnnnb",
		"bnnnnnnnnb",
		"bnnnnnnnnb",
		"bbbbbbbbbb",
	},
	{ // F4: jembatan
		"..........",
		"..ssssss..",
		".ss....ss.",
		"ss......ss",
		"ssssssssss",
		"s.ww..ww.s",
		"wwwwwwwwww",
		"wwwwwwwwww",
	},
}

var badgePalette = pixel.Palette{
	'x': "#333c57", 'w': "#f4f4f4", 'k': "#1a1c2c", // gelembung
	'p': "#b06c3a", 'y': "#f4e4c1", // gulungan
	'b': "#566c86", 'n': "#7a4a2a", 'g': "#ffcd75", // peti
	's': "#94b0c2", // batu jembatan (w = air, ditimpa di bawah)
}

var bridgePalette = pixel.Palette{'s': "#94b0c2", 'w': "#41a6f6"}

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

// Data URI yang sudah jadi (diisi di initArt).
var (
	heroImg  []string // indeks = level-1
	badgeImg []string // indeks = Floor.Index
	lockImg  string
)

func initArt() {
	heroImg = make([]string, len(levelPalettes))
	for i, pal := range levelPalettes {
		sprite := gnomeBase
		if i == len(levelPalettes)-1 {
			sprite = gnomeChampion
		}
		heroImg[i] = pixel.DataURI(pixel.SVG(sprite, pal, 8))
	}
	badgeImg = make([]string, len(badgeSprites))
	for i, sp := range badgeSprites {
		pal := badgePalette
		if i == 3 {
			pal = bridgePalette
		}
		badgeImg[i] = pixel.DataURI(pixel.SVG(sp, pal, 5))
	}
	lockImg = pixel.DataURI(pixel.SVG(lockSprite, lockPalette, 5))
}

func heroImage(level int) string {
	if level < 1 {
		level = 1
	}
	if level > len(heroImg) {
		level = len(heroImg)
	}
	return "![" + levelNames[level-1] + "](" + heroImg[level-1] + ")"
}

func badgeImage(f *Floor) string { return "![" + f.ID + " badge](" + badgeImg[f.Index] + ")" }
func lockImage() string          { return "![locked](" + lockImg + ")" }
