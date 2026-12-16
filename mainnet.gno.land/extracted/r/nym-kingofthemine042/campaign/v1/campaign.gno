// Package campaign keeps the levels of the King of the Mine story mode: what
// each level asks, allows and gives. Only the settings
// live here. The game server reads them and plays the levels against its
// bots; the matches, the stars and the rewards stay in the game, so playing a
// level writes nothing on chain. Only the admin adds or tunes a level.
package campaign

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
)

const (
	// MaxChapters and MaxLevels bound the campaign, and so the state.
	MaxChapters = 16
	MaxLevels   = 64
	maxNameLen  = 32
	maxLineLen  = 96
	// MinSeconds and MaxSeconds bound a level's length.
	MinSeconds = 60
	MaxSeconds = 900
	// MaxGems bounds a starting stock, a goal and a star threshold, in
	// milli-gems: a million gems.
	MaxGems int64 = 1_000_000_000
	// MaxNuggets bounds the nuggets of a first clear.
	MaxNuggets int64 = 1_000
	// MaxTrolls bounds the trolls of a level.
	MaxTrolls = 2
	numBots   = 3 // Easy, Normal, Hard
)

// What a level opens, for both players, as bits of `open`: a building by its
// number in the game, then the tap upgrades and the heroes.
const (
	openProspector   int64 = 1 << 1
	openMineShaft    int64 = 1 << 2
	openCrystalForge int64 = 1 << 3
	openStrongbox    int64 = 1 << 4
	openGuardPost    int64 = 1 << 5
	OpenPickaxe      int64 = 1 << 8
	OpenInstinct     int64 = 1 << 9
	OpenHeroes       int64 = 1 << 10
	openAll          int64 = 1<<11 - 1
)

// The attacks a player may send, as bits of `attacks` and `botAttacks`: an
// attack kind by its number in the game.
const (
	attackRats      int64 = 1 << 0
	attackRaid      int64 = 1 << 1
	attackCaveIn    int64 = 1 << 2
	attackIntercept int64 = 1 << 3
	attackConvoy    int64 = 1 << 4
	attackTrap      int64 = 1 << 5
	attacksAll      int64 = 1<<6 - 1
)

// The goals that clear a level; `target` says how much.
const (
	GoalWin         = iota // win the duel
	GoalHandMined          // mine target milli-gems by hand
	GoalProspectors        // own target Prospectors at the end
	GoalChase              // chase target intruders out of your mine
	GoalRaidLoss           // lose less than target milli-gems to raids
	GoalTrolls             // knock out target trolls
	GoalWinWithHero        // win with at least one hero hired
	NumGoals
)

// A level's rules beyond the above: the player's
// race, multipliers in basis points (NeutralBP leaves a thing as it is),
// the bot's starting stock, what the level closes, and a second goal.
const (
	AnyRace         = -1 // `you`: the player chooses their race
	NoGoal          = -1 // `goal2`: no second goal
	NeutralBP int64 = 10_000
	ModMinBP  int64 = 2_500
	ModMaxBP  int64 = 40_000
	// Bits of `flags`, for the player only: tapping the crystal is closed
	// (the buildings mine alone), chasing by hand is closed (only Guard
	// posts chase).
	NoTap    int64 = 1 << 0
	NoChase  int64 = 1 << 1
	flagsAll int64 = 1<<2 - 1
)

type level struct {
	chapter    int64 // 1-based
	name, line string
	botRace    int64 // the bot's race, settings key "race"
	botLevel   int64 // the bot's level, Easy, Normal or Hard: settings key "bot"
	seconds    int64
	stock      int64 // milli-gems each player starts with
	open       int64
	attacks    int64 // what the player may send
	botAttacks int64 // what the bot may send
	trolls     int64
	goal       int64
	target     int64
	stars      [3]int64 // the hoard at the end, in milli-gems, for 1, 2 and 3 stars
	nuggets    int64    // given by the first clear
	title      string   // a title given by the first clear, "" for none
	rules      rules
}

// rules are what a level adds to a plain duel (see AnyRace).
type rules struct {
	you       int64 // the race the player must play, AnyRace for their choice
	tapBP     int64 // what the player's taps on the crystal mine
	buildBP   int64 // the price of the player's buildings
	prodBP    int64 // what the player's buildings produce
	botProdBP int64 // what the bot's buildings produce
	botStock  int64 // the bot's starting milli-gems
	flags     int64 // NoTap, NoChase
	goal2     int64 // a second goal to reach as well, NoGoal for none
	target2   int64
}

var (
	admin        address // the deployer, until they hand the realm over
	pendingAdmin address // the admin ProposeAdmin named, until they accept
	chapters     []string
	levels       []level // a level's number is its place, from 1
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("campaign: only the admin can do this")
	}
}

// ProposeAdmin starts handing the admin role to addr. The handover completes
// only when addr calls AcceptAdmin, so a typo cannot lock the realm.
func ProposeAdmin(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("campaign: invalid address")
	}
	pendingAdmin = addr
}

// AcceptAdmin completes a handover started by ProposeAdmin.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("campaign: no admin handover pending for this address")
	}
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminChanged", "admin", caller.String())
}

// AddChapter adds a chapter at the end of the campaign.
func AddChapter(cur realm, name string) {
	assertAdmin(cur)
	if len(chapters) >= MaxChapters {
		panic("campaign: at most " + strconv.Itoa(MaxChapters) + " chapters")
	}
	assertText(name, maxNameLen, "a chapter name")
	chapters = append(chapters, name)
	chain.Emit("ChapterAdded", "chapter", strconv.Itoa(len(chapters)))
}

// SetChapter renames the chapter of number chapter, from 1.
func SetChapter(cur realm, chapter int, name string) {
	assertAdmin(cur)
	if chapter < 1 || chapter > len(chapters) {
		panic("campaign: no such chapter")
	}
	assertText(name, maxNameLen, "a chapter name")
	chapters[chapter-1] = name
	chain.Emit("ChapterSet", "chapter", strconv.Itoa(chapter))
}

// AddLevel adds a level at the end of the campaign. settings are the level's
// "key=value" pairs, separated by ";", the keys of LevelsJSON:
//
//	chapter=1;name=First Swing;seconds=120;stock=100000;goal=1;target=120000;stars=200000,260000,320000;nuggets=10
//
// Gems are in milli-gems; open, attacks, botAttacks and flags are bit sets
// (see OpenPickaxe and NoTap); stars are the three thresholds, separated by
// ",". A key left out takes its neutral value: 0 or "" for most, AnyRace for
// you, NeutralBP for the multipliers, the player's stock for botStock, and
// NoGoal for goal2.
func AddLevel(cur realm, settings string) {
	assertAdmin(cur)
	if len(levels) >= MaxLevels {
		panic("campaign: at most " + strconv.Itoa(MaxLevels) + " levels")
	}
	levels = append(levels, makeLevel(settings))
	chain.Emit("LevelAdded", "level", strconv.Itoa(len(levels)))
}

// SetLevel replaces the settings of the level of number number, from 1, to
// tune it; settings are as in AddLevel.
func SetLevel(cur realm, number int, settings string) {
	assertAdmin(cur)
	if number < 1 || number > len(levels) {
		panic("campaign: no such level")
	}
	levels[number-1] = makeLevel(settings)
	chain.Emit("LevelSet", "level", strconv.Itoa(number))
}

// The keys of a level's settings, in the order LevelsJSON writes them.
const (
	keyChapter = iota
	keyName
	keyLine
	keyRace
	keyBot
	keySeconds
	keyStock
	keyOpen
	keyAttacks
	keyBotAttacks
	keyTrolls
	keyGoal
	keyTarget
	keyStars
	keyNuggets
	keyTitle
	keyYou
	keyTapBP
	keyBuildBP
	keyProdBP
	keyBotProdBP
	keyBotStock
	keyFlags
	keyGoal2
	keyTarget2
	numKeys
)

var keyNames = [numKeys]string{
	"chapter", "name", "line", "race", "bot", "seconds", "stock", "open", "attacks", "botAttacks",
	"trolls", "goal", "target", "stars", "nuggets", "title", "you", "tapBP", "buildBP", "prodBP",
	"botProdBP", "botStock", "flags", "goal2", "target2",
}

// number is where level l keeps setting key, when it is a number: nil for
// a text or the stars.
func (l *level) number(key int) *int64 {
	switch key {
	case keyChapter:
		return &l.chapter
	case keyRace:
		return &l.botRace
	case keyBot:
		return &l.botLevel
	case keySeconds:
		return &l.seconds
	case keyStock:
		return &l.stock
	case keyOpen:
		return &l.open
	case keyAttacks:
		return &l.attacks
	case keyBotAttacks:
		return &l.botAttacks
	case keyTrolls:
		return &l.trolls
	case keyGoal:
		return &l.goal
	case keyTarget:
		return &l.target
	case keyNuggets:
		return &l.nuggets
	case keyYou:
		return &l.rules.you
	case keyTapBP:
		return &l.rules.tapBP
	case keyBuildBP:
		return &l.rules.buildBP
	case keyProdBP:
		return &l.rules.prodBP
	case keyBotProdBP:
		return &l.rules.botProdBP
	case keyBotStock:
		return &l.rules.botStock
	case keyFlags:
		return &l.rules.flags
	case keyGoal2:
		return &l.rules.goal2
	case keyTarget2:
		return &l.rules.target2
	}
	return nil
}

// text is where level l keeps setting key, when it is a text: nil
// otherwise.
func (l *level) text(key int) *string {
	switch key {
	case keyName:
		return &l.name
	case keyLine:
		return &l.line
	case keyTitle:
		return &l.title
	}
	return nil
}

// makeLevel reads a level's settings (AddLevel), checks them and returns
// the level. It reads them in one pass over their characters (~1,600 gas
// each on chain); the admin sends a level once, and no match reads them.
// Names and lines hold no ";" (assertText), so the pairs need no escaping.
func makeLevel(settings string) level {
	made := level{rules: rules{you: AnyRace, tapBP: NeutralBP, buildBP: NeutralBP, prodBP: NeutralBP, botProdBP: NeutralBP, goal2: NoGoal}}
	var given [numKeys]bool
	key := -1
	at, equals := 0, -1 // where the pair starts, and its "=" (-1 until met)
	for i, char := range settings + ";" {
		switch {
		case char == '=' && equals < 0:
			equals = i
		case char == ';':
			if equals < 0 {
				panic("campaign: a setting is key=value, not " + strconv.Quote(settings[at:i]))
			}
			key = keyOf(settings[at:equals], key+1)
			if given[key] {
				panic("campaign: " + keyNames[key] + " is given twice")
			}
			given[key] = true
			made.set(key, settings[equals+1:i])
			at, equals = i+1, -1
		}
	}
	if !given[keyBotStock] {
		made.rules.botStock = made.stock
	}
	made.check()
	return made
}

// keyOf is the key named name, looked for from key next on: the server
// sends the keys in order.
func keyOf(name string, next int) int {
	for i := 0; i < numKeys; i++ {
		key := (next + i) % numKeys
		if keyNames[key] == name {
			return key
		}
	}
	panic("campaign: unknown setting " + strconv.Quote(name))
}

// set sets setting key of level l to value, as written in the settings.
func (l *level) set(key int, value string) {
	if text := l.text(key); text != nil {
		*text = value
		return
	}
	if key == keyStars {
		thresholds := strings.Split(value, ",")
		if len(thresholds) != len(l.stars) {
			panic("campaign: stars are three thresholds, separated by commas")
		}
		for i := range l.stars {
			l.stars[i] = parseNumber(key, thresholds[i])
		}
		return
	}
	*l.number(key) = parseNumber(key, value)
}

func parseNumber(key int, value string) int64 {
	number, ok := codec.ParseInt(value)
	if !ok {
		panic("campaign: " + keyNames[key] + " is a number, not " + strconv.Quote(value))
	}
	return number
}

// check panics unless level l can be played.
func (l level) check() {
	if l.chapter < 1 || l.chapter > int64(len(chapters)) {
		panic("campaign: no such chapter")
	}
	assertText(l.name, maxNameLen, "a level name")
	if l.line != "" {
		assertText(l.line, maxLineLen, "a level line")
	}
	if l.botRace < 0 || l.botRace >= glossary.NumRaces {
		panic("campaign: unknown race")
	}
	if l.botLevel < 0 || l.botLevel >= numBots {
		panic("campaign: unknown bot level")
	}
	if l.seconds < MinSeconds || l.seconds > MaxSeconds {
		panic("campaign: a level lasts " + strconv.Itoa(MinSeconds) + " to " + strconv.Itoa(MaxSeconds) + " seconds")
	}
	assertGems(l.stock, "the starting stock")
	if l.open < 0 || l.open&^openAll != 0 {
		panic("campaign: unknown bits in open")
	}
	if l.attacks < 0 || l.attacks&^attacksAll != 0 || l.botAttacks < 0 || l.botAttacks&^attacksAll != 0 {
		panic("campaign: unknown attack kinds")
	}
	if l.trolls < 0 || l.trolls > MaxTrolls {
		panic("campaign: at most " + strconv.Itoa(MaxTrolls) + " trolls")
	}
	if l.goal < 0 || l.goal >= NumGoals {
		panic("campaign: unknown goal")
	}
	assertGems(l.target, "the goal")
	if l.stars[0] <= 0 || l.stars[0] >= l.stars[1] || l.stars[1] >= l.stars[2] {
		panic("campaign: the star thresholds must grow, from above 0")
	}
	assertGems(l.stars[2], "a star threshold")
	if l.nuggets < 0 || l.nuggets > MaxNuggets {
		panic("campaign: a level gives 0 to " + strconv.FormatInt(MaxNuggets, 10) + " nuggets")
	}
	if l.title != "" && !codec.IsID(l.title) {
		panic("campaign: a title is 1 to " + strconv.Itoa(codec.MaxIDLen) + " lowercase letters, digits and hyphens")
	}
	levelRules := l.rules
	if levelRules.you < AnyRace || levelRules.you >= glossary.NumRaces {
		panic("campaign: unknown race")
	}
	for _, bp := range [4]int64{levelRules.tapBP, levelRules.buildBP, levelRules.prodBP, levelRules.botProdBP} {
		if bp < ModMinBP || bp > ModMaxBP {
			panic("campaign: a multiplier is " + strconv.FormatInt(ModMinBP, 10) + " to " + strconv.FormatInt(ModMaxBP, 10) + " basis points")
		}
	}
	assertGems(levelRules.botStock, "the bot's starting stock")
	if levelRules.flags < 0 || levelRules.flags&^flagsAll != 0 {
		panic("campaign: unknown flags")
	}
	if levelRules.goal2 != NoGoal && (levelRules.goal2 < 0 || levelRules.goal2 >= NumGoals || levelRules.goal2 == l.goal) {
		panic("campaign: the second goal is NoGoal or another goal")
	}
	assertGems(levelRules.target2, "the second goal")
}

func assertGems(milliGems int64, what string) {
	if milliGems < 0 || milliGems > MaxGems {
		panic("campaign: " + what + " is 0 to " + strconv.FormatInt(MaxGems, 10) + " milli-gems")
	}
}

// assertText accepts plain text: ASCII letters, digits, spaces and a few
// signs. A text holds no ";", so that it fits in a level's settings.
func assertText(text string, maxLen int, what string) {
	if len(text) == 0 || len(text) > maxLen {
		panic("campaign: " + what + " is 1 to " + strconv.Itoa(maxLen) + " characters")
	}
	for _, char := range text {
		ok := char >= 'a' && char <= 'z' || char >= 'A' && char <= 'Z' || char >= '0' && char <= '9'
		switch char {
		case ' ', '!', '?', ',', '.', '-', '\'', ':':
			ok = true
		}
		if !ok {
			panic("campaign: " + what + " holds letters, digits, spaces and ! ? , . - ' : only")
		}
	}
}

// Admin is the address that manages the campaign.
func Admin() address { return admin }

// PendingAdmin is the address ProposeAdmin named, "" when none waits.
func PendingAdmin() address { return pendingAdmin }
