package campaign

import (
	"strconv"

	"gno.land/p/nym-kingofthemine042/codec/v1"
)

// LevelsJSON lists the chapters and the levels, in order, for the game
// server: each level's number "n", then its settings, under the keys
// AddLevel reads. Gems are in milli-gems.
//
//	{"chapters":["The Crystal"],"levels":[{"n":1,"chapter":1,"name":"First Swing",
//	 "line":"…","race":0,"bot":0,"seconds":120,"stock":100000,"open":256,"attacks":0,
//	 "botAttacks":0,"trolls":0,"goal":1,"target":120000,"stars":[200000,260000,320000],
//	 "nuggets":10,"title":"","you":-1,"tapBP":10000,"buildBP":10000,"prodBP":10000,
//	 "botProdBP":10000,"botStock":100000,"flags":0,"goal2":-1,"target2":0}]}
func LevelsJSON() string {
	chapterNames := make([]string, 0, len(chapters))
	for _, name := range chapters {
		chapterNames = append(chapterNames, codec.Str(name))
	}
	rows := make([]string, 0, len(levels))
	for i, story := range levels {
		fields := make([]string, 0, 1+numKeys)
		fields = append(fields, codec.Field("n", strconv.Itoa(i+1)))
		for key := 0; key < numKeys; key++ {
			fields = append(fields, codec.Field(keyNames[key], story.value(key)))
		}
		rows = append(rows, codec.Obj(fields...))
	}
	return codec.Obj(codec.Field("chapters", codec.Arr(chapterNames)), codec.Field("levels", codec.Arr(rows)))
}

// value is setting key of level l as a JSON value.
func (l *level) value(key int) string {
	if text := l.text(key); text != nil {
		return codec.Str(*text)
	}
	if key == keyStars {
		return codec.Arr([]string{codec.Int(l.stars[0]), codec.Int(l.stars[1]), codec.Int(l.stars[2])})
	}
	return codec.Int(*l.number(key))
}

// Levels is how many levels the campaign has.
func Levels() int { return len(levels) }
