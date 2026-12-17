package rigging

import (
	"strconv"
	"strings"
)

// Teaching levels run 1 to 6 in order; level 7 is tonight's rigging, drawn
// from the day number.
const (
	TeachingLevels = 6
	NightlyLevel   = 7
	MaxLevel       = 7
)

// LevelShape returns the shape of a level. For the nightly level, seed is the
// day number; for the others it is ignored. It panics on an unknown level.
func LevelShape(level int, seed int64) Shape {
	var s Shape
	switch level {
	case 1:
		s = levelPlainFall()
	case 2:
		s = levelSharedHold()
	case 3:
		s = levelGhostPair()
	case 4:
		s = levelHiddenHold()
	case 5:
		s = levelMixedOne()
	case 6:
		s = levelMixedTwo()
	}
	if level >= 1 && level <= TeachingLevels {
		s.Blurb = Blurb(s) // told from the things, so it is true of what hangs there
		return s
	}
	switch level {
	case NightlyLevel:
		s = Generate(seed, Options{Ghost: true, Hidden: true, Shared: true, Plain: true})
		s.Level = NightlyLevel
		s.Name = "Tonight’s rigging"
		s.Blurb = "A new rigging every night. " + Blurb(s)
		s.Title = "Tonight’s mix of rules"
		s.Lesson = "Several rules can turn up in one rigging, and it is new each night."
		return s
	}
	panic("unknown level: " + strconv.Itoa(level))
}

// TwinPairs lists each pair of things that hold each other, once, as
// {first, second, rope from first to second, rope from second to first}.
func TwinPairs(s Shape) [][4]int {
	var out [][4]int
	for i, r := range s.Ropes {
		for j, q := range s.Ropes {
			if r.From == q.To && r.To == q.From && r.From < r.To {
				out = append(out, [4]int{r.From, r.To, i, j})
			}
		}
	}
	return out
}

// HasGhost reports whether cutting the right rope in this shape can leave a
// ghost pair: two things that hold only each other.
func HasGhost(s Shape) bool {
	for _, r := range s.Ropes {
		for _, q := range s.Ropes {
			if r.From == q.To && r.To == q.From {
				return true
			}
		}
	}
	return false
}

func levelPlainFall() Shape {
	return Shape{
		Level:  1,
		Title:  "Plain fall",
		Name:   "The brass lantern",
		Lesson: "Cut a rope and everything that hung only from it falls.",
		Things: []Def{
			{KindHook, "Beam hook"},        // 0
			{KindHook, "Rafter hook"},      // 1
			{KindLantern, "Brass lantern"}, // 2
			{KindBarrel, "Oak barrel"},     // 3
			{KindLantern, "Tin lantern"},   // 4
			{KindKeg, "Ale keg"},           // 5
			{KindSign, "Inn sign"},         // 6
		},
		Ropes: []Rope{
			{0, 0, 2}, // 0: beam hook -> brass lantern
			{2, 0, 3}, // 1: brass lantern -> oak barrel
			{2, 1, 4}, // 2: brass lantern -> tin lantern
			{3, 0, 5}, // 3: oak barrel -> ale keg
			{1, 0, 6}, // 4: rafter hook -> inn sign
		},
	}
}

func levelSharedHold() Shape {
	return Shape{
		Level:  2,
		Title:  "Shared hold",
		Name:   "The chandelier",
		Lesson: "A thing held by two ropes stays until both are cut.",
		Things: []Def{
			{KindHook, "Left hook"},        // 0
			{KindHook, "Right hook"},       // 1
			{KindLantern, "Left lantern"},  // 2
			{KindLantern, "Right lantern"}, // 3
			{KindChandelier, "Chandelier"}, // 4
			{KindBarrel, "Spare barrel"},   // 5
		},
		Ropes: []Rope{
			{0, 0, 2}, // 0: left hook -> left lantern
			{1, 0, 3}, // 1: right hook -> right lantern
			{2, 0, 4}, // 2: left lantern -> chandelier
			{3, 0, 4}, // 3: right lantern -> chandelier
			{2, 1, 5}, // 4: left lantern -> spare barrel
		},
	}
}

func levelGhostPair() Shape {
	return Shape{
		Level:  3,
		Title:  "Ghost pair",
		Name:   "The oak barrel",
		Lesson: "Two things tied only to each other stay, even with nothing above them. To let them fall, cut a rope between them while the rafters still reach them.",
		Things: []Def{
			{KindHook, "Rafter hook"},       // 0
			{KindBarrel, "Oak barrel"},      // 1
			{KindLantern, "Tin lantern"},    // 2
			{KindLantern, "Copper lantern"}, // 3
			{KindKeg, "Spare keg"},          // 4
		},
		Ropes: []Rope{
			{0, 0, 1}, // 0: rafter hook -> oak barrel
			{1, 0, 2}, // 1: oak barrel -> tin lantern
			{2, 0, 3}, // 2: tin lantern -> copper lantern
			{3, 0, 2}, // 3: copper lantern -> tin lantern
			{1, 1, 4}, // 4: oak barrel -> spare keg
		},
	}
}

func levelHiddenHold() Shape {
	return Shape{
		Level:  4,
		Title:  "Hidden hold",
		Name:   "The ledger",
		Lesson: "A thing listed somewhere else in the tavern is held even with no rope.",
		Things: []Def{
			{KindHook, "Ceiling hook"},     // 0
			{KindBarrel, "Oak barrel"},     // 1
			{KindLantern, "Brass lantern"}, // 2
			{KindKeg, "Ale keg"},           // 3
		},
		Ropes: []Rope{
			{0, 0, 1}, // 0: ceiling hook -> oak barrel
			{1, 0, 2}, // 1: oak barrel -> brass lantern
			{1, 1, 3}, // 2: oak barrel -> ale keg
		},
		Hidden: []Hidden{
			{WhereLedger, "", 3}, // the ledger lists the ale keg
		},
	}
}

func levelMixedOne() Shape {
	return Shape{
		Level:  5,
		Title:  "Two hooks, one pocket",
		Name:   "The pocket",
		Lesson: "Shared holds and hidden holds in one rigging. Work out what holds what.",
		Things: []Def{
			{KindHook, "Left hook"},        // 0
			{KindHook, "Right hook"},       // 1
			{KindBarrel, "Oak barrel"},     // 2
			{KindLantern, "Brass lantern"}, // 3
			{KindChandelier, "Chandelier"}, // 4
			{KindKeg, "Ale keg"},           // 5
		},
		Ropes: []Rope{
			{0, 0, 2}, // 0: left hook -> oak barrel
			{1, 0, 3}, // 1: right hook -> brass lantern
			{2, 0, 4}, // 2: oak barrel -> chandelier
			{3, 0, 4}, // 3: brass lantern -> chandelier
			{2, 1, 5}, // 4: oak barrel -> ale keg
		},
		Hidden: []Hidden{
			{WherePocket, "p04", 4}, // the gnome's pocket holds the chandelier
		},
	}
}

func levelMixedTwo() Shape {
	return Shape{
		Level:  6,
		Title:  "The whole tavern",
		Name:   "The key ring",
		Lesson: "A shared hold, a ghost pair and a hidden hold together.",
		Things: []Def{
			{KindHook, "Beam hook"},         // 0
			{KindHook, "Lintel hook"},       // 1
			{KindBarrel, "Oak barrel"},      // 2
			{KindLantern, "Brass lantern"},  // 3
			{KindChandelier, "Chandelier"},  // 4
			{KindBell, "Small bell"},        // 5
			{KindLantern, "Tin lantern"},    // 6
			{KindLantern, "Copper lantern"}, // 7
			{KindKeg, "Ale keg"},            // 8
		},
		Ropes: []Rope{
			{0, 0, 2}, // 0: beam hook -> oak barrel
			{1, 0, 3}, // 1: lintel hook -> brass lantern
			{2, 0, 4}, // 2: oak barrel -> chandelier
			{3, 0, 4}, // 3: brass lantern -> chandelier
			{4, 0, 5}, // 4: chandelier -> small bell
			{2, 1, 6}, // 5: oak barrel -> tin lantern
			{6, 0, 7}, // 6: tin lantern -> copper lantern
			{7, 0, 6}, // 7: copper lantern -> tin lantern
			{3, 1, 8}, // 8: brass lantern -> ale keg
		},
		Hidden: []Hidden{
			{WhereRing, "keeper", 8}, // the keeper's key ring holds the ale keg
		},
	}
}

// kindNouns gives, for each kind of thing that hangs, its singular and plural
// as the blurb says them, in the order the blurb lists them.
var kindNouns = []struct{ kind, one, many string }{
	{KindLantern, "lantern", "lanterns"},
	{KindBarrel, "barrel", "barrels"},
	{KindKeg, "keg", "kegs"},
	{KindChandelier, "chandelier", "chandeliers"},
	{KindSign, "inn sign", "inn signs"},
	{KindBell, "bell", "bells"},
}

var numberWords = []string{"no", "a", "two", "three", "four", "five", "six", "seven", "eight", "nine"}

// Blurb says what hangs in a shape: every kind of thing that is not a hook, with
// how many there are, and the place that keeps things on the wall, if any. It
// names no rule.
func Blurb(s Shape) string {
	var parts []string
	total := 0
	for _, k := range kindNouns {
		n := 0
		for _, d := range s.Things {
			if d.Kind == k.kind {
				n++
			}
		}
		if n == 0 {
			continue
		}
		total += n
		if n == 1 {
			article := "a "
			if k.one[0] == 'i' {
				article = "an "
			}
			parts = append(parts, article+k.one)
		} else {
			parts = append(parts, numberWords[n]+" "+k.many)
		}
	}
	list := ""
	for i, p := range parts {
		switch {
		case i == 0:
			list = p
		case i == len(parts)-1:
			list += " and " + p
		default:
			list += ", " + p
		}
	}
	verb := " hang"
	if total == 1 {
		verb = " hangs"
	}
	out := strings.ToUpper(list[:1]) + list[1:] + verb + " in the rafters"
	if len(s.Hidden) > 0 {
		noun := map[string]string{WhereLedger: "a ledger board", WherePocket: "a gnome’s pocket", WhereRing: "a key ring"}[s.Hidden[0].Where]
		out += ", and " + noun + " hangs on the wall"
	}
	return out + ". Call what falls."
}

// ShortName is the name of a thing as a small tag says it: its first word. No two
// things that are not hooks share one in any rigging, so a short tag is never
// ambiguous.
func ShortName(name string) string {
	return firstWord(name)
}

// RuleNames lists, in the order the game teaches them, the rules a rigging shows: a
// shared hold (a thing with two ropes above it), a ghost pair (two things that hold each
// other) and a hidden hold (a place that lists a thing). A rigging with none of them
// shows a plain fall.
func RuleNames(s Shape) []string {
	var out []string
	// the two ropes of a ghost pair hold the twins to each other: they are not a second hold from above
	loop := map[int]bool{}
	for _, tp := range TwinPairs(s) {
		loop[tp[2]], loop[tp[3]] = true, true
	}
	into := map[int]int{}
	for i, r := range s.Ropes {
		if !loop[i] {
			into[r.To]++
		}
	}
	shared := false
	for _, n := range into {
		if n > 1 {
			shared = true
		}
	}
	if shared {
		out = append(out, "shared hold")
	}
	if len(TwinPairs(s)) > 0 {
		out = append(out, "ghost pair")
	}
	if len(s.Hidden) > 0 {
		out = append(out, "hidden hold")
	}
	if len(out) == 0 {
		out = append(out, "plain fall")
	}
	return out
}
