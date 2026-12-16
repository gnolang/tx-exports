package rigging

import "strconv"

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
	switch level {
	case 1:
		return levelPlainFall()
	case 2:
		return levelSharedHold()
	case 3:
		return levelGhostPair()
	case 4:
		return levelHiddenHold()
	case 5:
		return levelMixedOne()
	case 6:
		return levelMixedTwo()
	case NightlyLevel:
		s := Generate(seed, Options{Ghost: true, Hidden: true, Shared: true, Plain: true})
		s.Level = NightlyLevel
		s.Name = "Tonight’s rigging"
		s.Blurb = "A new rigging every night, with more than one rule in it. Call what falls."
		s.Title = "Any rule, new each night"
		s.Lesson = "Several of the rules can turn up in one rigging. Call the drop, then cut."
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
		Blurb:  "A lantern, a barrel, a keg and an inn sign hang in the rafters. Call what falls.",
		Lesson: "Cut a rope and everything that hung only from it falls.",
		Things: []Def{
			{KindHook, "Beam hook"},        // 0
			{KindHook, "Wall hook"},        // 1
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
			{1, 0, 6}, // 4: wall hook -> inn sign
		},
	}
}

func levelSharedHold() Shape {
	return Shape{
		Level:  2,
		Title:  "Shared hold",
		Name:   "The chandelier",
		Blurb:  "A chandelier hangs between two lanterns. Call what falls.",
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
		Name:   "The twins",
		Blurb:  "Two lanterns hang one under the other, below an oak barrel. Call what falls.",
		Lesson: "Two things tied only to each other never fall, even with nothing above them.",
		Things: []Def{
			{KindHook, "Rafter hook"},       // 0
			{KindBarrel, "Oak barrel"},      // 1
			{KindLantern, "Twin lantern A"}, // 2
			{KindLantern, "Twin lantern B"}, // 3
			{KindKeg, "Spare keg"},          // 4
		},
		Ropes: []Rope{
			{0, 0, 1}, // 0: rafter hook -> oak barrel
			{1, 0, 2}, // 1: oak barrel -> twin lantern A
			{2, 0, 3}, // 2: twin lantern A -> twin lantern B
			{3, 0, 2}, // 3: twin lantern B -> twin lantern A
			{1, 1, 4}, // 4: oak barrel -> spare keg
		},
	}
}

func levelHiddenHold() Shape {
	return Shape{
		Level:  4,
		Title:  "Hidden hold",
		Name:   "The ledger",
		Blurb:  "A ledger board hangs on the wall beside the rafters. Call what falls.",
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
		Blurb:  "A gnome’s pocket hangs on the wall beside two lanterns and a barrel. Call what falls.",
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
		Blurb:  "A key ring hangs on the wall, and the rafters are busy. Call what falls.",
		Lesson: "A shared hold, a ghost pair and a hidden hold together.",
		Things: []Def{
			{KindHook, "Beam hook"},         // 0
			{KindHook, "Lintel hook"},       // 1
			{KindBarrel, "Oak barrel"},      // 2
			{KindLantern, "Brass lantern"},  // 3
			{KindChandelier, "Chandelier"},  // 4
			{KindBell, "Brass bell"},        // 5
			{KindLantern, "Twin lantern A"}, // 6
			{KindLantern, "Twin lantern B"}, // 7
			{KindKeg, "Ale keg"},            // 8
		},
		Ropes: []Rope{
			{0, 0, 2}, // 0: beam hook -> oak barrel
			{1, 0, 3}, // 1: lintel hook -> brass lantern
			{2, 0, 4}, // 2: oak barrel -> chandelier
			{3, 0, 4}, // 3: brass lantern -> chandelier
			{4, 0, 5}, // 4: chandelier -> brass bell
			{2, 1, 6}, // 5: oak barrel -> twin lantern A
			{6, 0, 7}, // 6: twin lantern A -> twin lantern B
			{7, 0, 6}, // 7: twin lantern B -> twin lantern A
			{3, 1, 8}, // 8: brass lantern -> ale keg
		},
		Hidden: []Hidden{
			{WhereRing, "keeper", 8}, // the keeper's key ring holds the ale keg
		},
	}
}
