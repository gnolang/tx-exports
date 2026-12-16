package gnomeart

// Slots an item can occupy. A gnome shows at most one item per slot (the
// newest one); every item it owns is still listed on its passport.
const (
	SlotBack = iota
	SlotBody
	SlotBelt
	SlotNeck
	SlotPlume
	SlotHat
	SlotShoulder
	SlotRightHand
	SlotLeftHand
	numSlots
)

// Item is a collectible a gnome earns at a verified stop.
type Item struct {
	Key  string
	Name string
	Slot int
	Art  string // SVG fragment in the gnome's 120x120 space
}

var items = []Item{
	{"nametag", "Name tag", SlotNeck,
		"<g><rect x='53' y='68' width='14' height='9' rx='1.5' fill='#f4efe6' stroke='#3a2a22' stroke-width='.6'/><path d='M55.5 71.5H64.5M55.5 74H62' stroke='#3f6fb5' stroke-width='.9'/></g>"},
	{"silvercoin", "Silver coin", SlotLeftHand,
		"<g><circle cx='33' cy='86' r='4.6' fill='#c9ccd3' stroke='#8d939e' stroke-width='.8'/><circle cx='33' cy='86' r='2.6' fill='none' stroke='#8d939e' stroke-width='.6'/></g>"},
	{"compass", "Swap compass", SlotLeftHand,
		"<g><circle cx='33' cy='85' r='5' fill='#e9b949' stroke='#8a6a1c' stroke-width='.8'/><circle cx='33' cy='85' r='3.6' fill='#fffaf0'/><path d='M33 81.8L34.2 85L33 88.2L31.8 85Z' fill='#c8423a'/></g>"},
	{"spool", "Thread spool", SlotBelt,
		"<g><rect x='70' y='83' width='9' height='2' rx='.6' fill='#8b5e3c'/><rect x='71' y='85' width='7' height='6' fill='#ff7ac6'/><rect x='70' y='91' width='9' height='2' rx='.6' fill='#8b5e3c'/></g>"},
	{"wolfmask", "Wolf mask", SlotHat,
		"<g transform='translate(54 37)'><path d='M-5 -1L-4 -6L-1 -3H1L4 -6L5 -1Q5 4 0 5Q-5 4 -5 -1Z' fill='#7a7f88'/><circle cx='-2' cy='0' r='.8' fill='#ffe58a'/><circle cx='2' cy='0' r='.8' fill='#ffe58a'/></g>"},
	{"golfclub", "Golf club", SlotRightHand,
		"<g><path d='M91 64L99 100' stroke='#c9ccd3' stroke-width='1.6'/><path d='M97 99Q100 103 104 101L103 98Z' fill='#7a7f88'/></g>"},
	{"apron", "Barkeep apron", SlotBody,
		"<g><path d='M50 72H70L72 99H48Z' fill='#f4e6c8'/><path d='M52 70L50 66M68 70L70 66' stroke='#f4e6c8' stroke-width='1.4'/><rect x='55' y='80' width='10' height='6' rx='1' fill='none' stroke='#c9b48a' stroke-width='.8'/></g>"},
	{"ballot", "Ballot scroll", SlotLeftHand,
		"<g><rect x='27' y='82' width='12' height='9' rx='1' fill='#f4efe6'/><rect x='26' y='81' width='2.4' height='11' rx='1.2' fill='#d9c2a0'/><path d='M30 85l1.5 1.5 3-3' stroke='#3f8f5a' stroke-width='1' fill='none'/></g>"},
	{"carddeck", "Card deck", SlotBelt,
		"<g><rect x='69' y='82' width='7' height='10' rx='1' fill='#f4efe6' stroke='#3a2a22' stroke-width='.5' transform='rotate(-10 72 87)'/><rect x='71' y='82' width='7' height='10' rx='1' fill='#fff' stroke='#3a2a22' stroke-width='.5'/><path d='M74.5 85.5l1.2 1.5-1.2 1.5-1.2-1.5z' fill='#c8423a'/></g>"},
	{"tankard", "Tankard", SlotRightHand,
		"<g><rect x='88' y='56' width='10' height='13' rx='1.5' fill='#b77b52' stroke='#6b4632' stroke-width='.8'/><path d='M98 59H101V66H98' stroke='#6b4632' stroke-width='1.4' fill='none'/><path d='M87.5 57Q90 52 93 55Q96 52 98.5 57Z' fill='#fffaf0'/><path d='M90 59V67M93 59V67M96 59V67' stroke='#6b4632' stroke-width='.5'/></g>"},
	{"dicepouch", "Dice pouch", SlotBelt,
		"<g><path d='M70 85Q69 94 75 94Q81 94 80 85Z' fill='#7d4bb0'/><path d='M70 85H80' stroke='#e9b949' stroke-width='1'/><rect x='76' y='88' width='5' height='5' rx='1' fill='#fff' stroke='#3a2a22' stroke-width='.4'/><circle cx='78.5' cy='90.5' r='.6' fill='#3a2a22'/></g>"},
	{"hammer", "Apprentice hammer", SlotRightHand,
		"<g><path d='M89 66L95 48' stroke='#8b5e3c' stroke-width='2'/><rect x='89' y='43' width='12' height='6' rx='1' fill='#7a7f88' transform='rotate(20 95 46)'/></g>"},
	{"cellarkey", "Cellar key", SlotBelt,
		"<g fill='none' stroke='#e9b949' stroke-width='1.3'><circle cx='73' cy='86' r='2.4'/><path d='M73 88.4V95M73 92H75.5M73 94.5H75'/></g>"},
	{"torch", "Torch", SlotRightHand,
		"<g><path d='M90 66L93 46' stroke='#6b4632' stroke-width='2.4'/><path d='M93 46Q87 39 92 31Q93 37 96 36Q99 40 93 46Z' fill='#ff9f3a'/><path d='M93 45Q90 41 93 36Q94 40 95.5 41Z' fill='#ffe58a'/><circle cx='93' cy='40' r='9' fill='url(#g)'/></g>"},
	{"tilecharm", "Tile charm", SlotNeck,
		"<g><path d='M56 66L60 70L64 66' stroke='#e9b949' stroke-width='.6' fill='none'/><rect x='56' y='70' width='8' height='8' rx='1.2' fill='#e07b33'/><path d='M58 72.5H62M58 75.5H62' stroke='#fffaf0' stroke-width='.8'/></g>"},
	{"spellscroll", "Spell scroll", SlotLeftHand,
		"<g><rect x='26' y='80' width='13' height='10' rx='1' fill='#f4e6c8'/><rect x='25' y='79' width='2.4' height='12' rx='1.2' fill='#d9c2a0'/><rect x='37.6' y='79' width='2.4' height='12' rx='1.2' fill='#d9c2a0'/><path d='M30 83H36M30 86H35' stroke='#7d4bb0' stroke-width='.8'/></g>"},
	{"anchorpin", "Anchor pin", SlotHat,
		"<g transform='translate(55 37)' fill='none' stroke='#e9b949' stroke-width='1.1'><circle cx='0' cy='-4' r='1.2'/><path d='M0 -2.8V4M-2.5 -1H2.5M-4 1.5Q0 6 4 1.5'/></g>"},
	{"robotbuddy", "Robot buddy", SlotShoulder,
		"<g><rect x='38' y='58' width='9' height='8' rx='2' fill='#c9ccd3' stroke='#7a7f88' stroke-width='.6'/><circle cx='40.8' cy='62' r='1' fill='#2a9d8f'/><circle cx='44.2' cy='62' r='1' fill='#2a9d8f'/><path d='M42.5 58V55' stroke='#7a7f88' stroke-width='.6'/><circle cx='42.5' cy='54.5' r='.9' fill='#c8423a'/></g>"},
	{"lantern", "Hearth lantern", SlotLeftHand,
		"<g><circle cx='33' cy='92' r='13' fill='url(#g)'/><path d='M29 84Q33 78 37 84' stroke='#3a2a22' stroke-width='1.4' fill='none'/><rect x='27.5' y='84' width='11' height='13' rx='2.6' fill='#3a2a22'/><rect x='29.8' y='86.3' width='6.4' height='8.4' rx='1.4' fill='#ffd27a'/></g>"},
	{"gembadge", "Builder's gem", SlotHat,
		"<g transform='translate(55 37)'><path d='M-4 -1L-2 -4H2L4 -1L0 4Z' fill='#4dffb0' stroke='#1e7368' stroke-width='.5'/><path d='M-4 -1H4M-2 -4L0 4L2 -4' stroke='#1e7368' stroke-width='.4' fill='none'/></g>"},
}

// founderPlume is the 1-of-1 Founder decoration: a golden feather.
const founderPlume = "<g><path d='M76 44Q90 30 94 14Q84 26 76 44Z' fill='#ffe58a' stroke='#b8901f' stroke-width='.6'/><path d='M77 42Q86 30 92 17' stroke='#b8901f' stroke-width='.5' fill='none'/></g>"

func itemByKey(k string) (Item, bool) {
	for _, it := range items {
		if it.Key == k {
			return it, true
		}
	}
	return Item{}, false
}

// ItemName returns the display name for an item key, or "" if unknown.
func ItemName(k string) string {
	it, ok := itemByKey(k)
	if !ok {
		return ""
	}
	return it.Name
}

// HasItem reports whether k is a known item key.
func HasItem(k string) bool {
	_, ok := itemByKey(k)
	return ok
}

// ItemIcon draws one item on its own small tile, for stop directories.
func ItemIcon(k string) string {
	it, ok := itemByKey(k)
	if !ok {
		return ""
	}
	return "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 120 120' width='72' height='72'>" +
		"<defs><radialGradient id='g' r='.5'><stop offset='0' stop-color='#ffd27a' stop-opacity='.85'/><stop offset='1' stop-color='#ffd27a' stop-opacity='0'/></radialGradient></defs>" +
		"<rect width='120' height='120' rx='22' fill='#24303a'/>" +
		"<g transform='translate(" + iconShift(it.Slot) + ") scale(1.9)'>" + it.Art + "</g></svg>"
}

// iconShift moves each slot's art to the middle of a 120 tile at scale 1.9.
func iconShift(slot int) string {
	switch slot {
	case SlotLeftHand:
		return "-3 -105"
	case SlotRightHand:
		return "-118 -50"
	case SlotBelt:
		return "-81 -110"
	case SlotNeck:
		return "-54 -78"
	case SlotHat:
		return "-45 -10"
	case SlotShoulder:
		return "-21 -55"
	case SlotBody:
		return "-54 -98"
	}
	return "0 0"
}

// ItemKeys lists every known item key.
func ItemKeys() []string {
	out := make([]string, 0, len(items))
	for _, it := range items {
		out = append(out, it.Key)
	}
	return out
}

// Levels: Wanderer, Regular, Veteran, Legend of the Tavern.
var levelNames = []string{"Wanderer", "Regular", "Veteran", "Legend of the Tavern"}

// LevelFor returns the level for a number of collected items.
func LevelFor(n int) int {
	switch {
	case n >= 13:
		return 3
	case n >= 7:
		return 2
	case n >= 3:
		return 1
	}
	return 0
}

// LevelName returns the display name of a level.
func LevelName(l int) string { return levelNames[clampLevel(l)] }
