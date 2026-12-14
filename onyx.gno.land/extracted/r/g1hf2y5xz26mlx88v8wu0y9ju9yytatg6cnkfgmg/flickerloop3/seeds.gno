package flickerloop3

import "chain/runtime"

func init(cur realm) {
	selfPath = cur.PkgPath()
	initCollection(cur)
	initRouter()
	seed(cur)
}

// Eight finished loops and one open jam, so the wall is not bare on first load.
// They are credited to the deployer, who can mint them like any creator.
//
// Seed frames are stored already padded to width x height (the same bytes
// normalizeFrame would return), so init() only appends. Running the checked
// normalizer over every seed frame costs far more gas than the chain's package
// approver will pay for, and the seeds are trusted constants anyway.
func seed(cur realm) {
	artist := cur.Previous().Address()
	h := runtime.ChainHeight()

	gf := gnomeFrames()
	mug := newLoop(KindSolo, artist, "Gnome Lifts a Mug", "", 18, 7, 4)
	for _, i := range []int{0, 1, 2, 3, 2, 1} {
		mug.frames = append(mug.frames, gf[i])
		mug.artists = append(mug.artists, artist)
	}
	mug.markPublished(h)

	lf := lanternFrames()
	lamp := newLoop(KindSolo, artist, "Lantern Over the Door", "", 12, 7, 6)
	for _, i := range []int{0, 1, 0, 2, 3, 1} {
		lamp.frames = append(lamp.frames, lf[i])
		lamp.artists = append(lamp.artists, artist)
	}
	lamp.markPublished(h)

	jam := newLoop(KindJam, artist, "Last Call",
		"A mug slides down the bar, left to right. Draw it where it is in your slot.", 24, 4, 6)
	jam.frames = make([]string, 6)
	jam.artists = make([]address, 6)
	openJams.Set(idKey(jam.id), jam)

	seedExtra(artist, h)
}

func seedExtra(artist address, h int64) {
	for _, s := range extraSeeds() {
		l := newLoop(KindSolo, artist, s.title, "", s.width, s.height, s.fps)
		l.frames = s.frames
		for range s.frames {
			l.artists = append(l.artists, artist)
		}
		l.markPublished(h)
	}
}

func gnomeFrames() []string {
	return []string{
		"      /\\          \n     /  \\         \n    /____\\        \n    (o  o)        \n   ( \\__/ )       \n    |    |  c[_]  \n  ==|____|======= ",
		"      /\\          \n     /  \\         \n    /____\\        \n    (o  o)  c[_]  \n   ( \\__/ )/      \n    |    |        \n  ==|____|======= ",
		"      /\\          \n     /  \\         \n    /____\\  c[_]  \n    (-  -)_/      \n   ( \\__/ )       \n    |    |        \n  ==|____|======= ",
		"      /\\      ~ ~ \n     /  \\   c[_]  \n    /____\\  /     \n    (^  ^) /      \n   ( \\__/ )       \n    |    |        \n  ==|____|======= ",
	}
}

func lanternFrames() []string {
	return []string{
		"    _||_    \n . /____\\ . \n   | /\\ |   \n - |(  )| - \n   | \\/ |   \n ' |____| ' \n    \\__/    ",
		"    _||_    \n   /____\\   \n   |  ) |   \n   | (( |   \n   | \\/ |   \n   |____|   \n    \\__/    ",
		"    _||_    \n   /____\\   \n   | (  |   \n   | )) |   \n   | \\/ |   \n   |____|   \n    \\__/    ",
		"    _||_    \n   /____\\   \n   |    |   \n   | .. |   \n   | \\/ |   \n   |____|   \n    \\__/    ",
	}
}

