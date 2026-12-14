package flickerloop2

import "chain/runtime"

func init(cur realm) {
	selfPath = cur.PkgPath()
	initCollection(cur)
	initRouter()
	seed(cur)
}

// Eight finished loops and one open jam, so the wall is not bare on first load.
// They are credited to the deployer, who can mint them like any creator.
func seed(cur realm) {
	artist := cur.Previous().Address()
	h := runtime.ChainHeight()

	mug := newLoop(KindSolo, artist, "Gnome Lifts a Mug", "", 18, 7, 4)
	for _, i := range []int{0, 1, 2, 3, 2, 1} {
		mug.frames = append(mug.frames, normalizeFrame(gnomeFrames[i], mug.width, mug.height))
		mug.artists = append(mug.artists, artist)
	}
	mug.markPublished(h)

	lamp := newLoop(KindSolo, artist, "Lantern Over the Door", "", 12, 7, 6)
	for _, i := range []int{0, 1, 0, 2, 3, 1} {
		lamp.frames = append(lamp.frames, normalizeFrame(lanternFrames[i], lamp.width, lamp.height))
		lamp.artists = append(lamp.artists, artist)
	}
	lamp.markPublished(h)

	jam := newLoop(KindJam, artist, "Last Call",
		"A mug slides down the bar, left to right. Draw it where it is in your slot.", 24, 4, 6)
	jam.frames = make([]string, 6)
	jam.artists = make([]address, 6)
	openJams.Set(idKey(jam.id), jam)

	// Six more tavern loops (seeds_extra.gno), so the wall feels lived in.
	for _, s := range extraSeeds {
		l := newLoop(KindSolo, artist, s.title, "", s.width, s.height, s.fps)
		for _, f := range s.frames {
			l.frames = append(l.frames, normalizeFrame(f, l.width, l.height))
			l.artists = append(l.artists, artist)
		}
		l.markPublished(h)
	}
}

var gnomeFrames = []string{
	"      /\\\n     /  \\\n    /____\\\n    (o  o)\n   ( \\__/ )\n    |    |  c[_]\n  ==|____|=======",
	"      /\\\n     /  \\\n    /____\\\n    (o  o)  c[_]\n   ( \\__/ )/\n    |    |\n  ==|____|=======",
	"      /\\\n     /  \\\n    /____\\  c[_]\n    (-  -)_/\n   ( \\__/ )\n    |    |\n  ==|____|=======",
	"      /\\      ~ ~\n     /  \\   c[_]\n    /____\\  /\n    (^  ^) /\n   ( \\__/ )\n    |    |\n  ==|____|=======",
}

var lanternFrames = []string{
	"    _||_\n . /____\\ .\n   | /\\ |\n - |(  )| -\n   | \\/ |\n ' |____| '\n    \\__/",
	"    _||_\n   /____\\\n   |  ) |\n   | (( |\n   | \\/ |\n   |____|\n    \\__/",
	"    _||_\n   /____\\\n   | (  |\n   | )) |\n   | \\/ |\n   |____|\n    \\__/",
	"    _||_\n   /____\\\n   |    |\n   | .. |\n   | \\/ |\n   |____|\n    \\__/",
}
