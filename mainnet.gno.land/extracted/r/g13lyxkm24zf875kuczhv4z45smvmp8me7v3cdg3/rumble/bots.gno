// Package rumble is Realm Rumble: a ladder where the players are programs.
//
// Each bot plays Trails, a light-cycle game from the gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails
// package. A bot is either a realm someone deployed (its code is public, so
// anyone can read its strategy and write a counter) or a no-code bot built
// from a few settings on a gnoweb form. Matches run on-chain, ratings use
// Elo, and every match can be replayed move by move in gnoweb.
//
// The referee is crash-proof: a bot that panics or burns gas can make a
// one-transaction match fail, but in a stepped match it simply loses on
// timeout. See Start, Step and Claim.
package rumble

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/p/nt/avl/v0"
)

// Kinds of bot.
const (
	KindCode  = "code"  // a realm that implements trails.Bot
	KindTuned = "tuned" // a no-code bot: settings run by trails.Tuned
	KindHouse = "house" // a no-code bot owned by this realm
	KindTest  = "test"  // a coded bot that misbehaves on purpose, to test the referee
)

// MaxTunedPerOwner limits how many no-code bots one address can create.
const MaxTunedPerOwner = 3

// Entry is a registered bot and its record.
type Entry struct {
	Name     string
	Kind     string
	PkgPath  string          // code bots: the bot's realm
	Owner    address         // who deployed or created it
	Bot      trails.Bot      // what the referee calls each turn
	Settings trails.Settings // no-code bots only
	Parent   string          // the bot this one was copied from, if any
	Declared bool            // true if Parent was declared, not verified

	Elo, Best          int
	Wins, Losses, Draw int
	Points             int
	Streak             int // current winning streak
	Badges             int // bit set, see badges.gno
	Joined             int64
	Recent             []int // latest match ids, newest last
}

var (
	bots    avl.Tree // name -> *Entry
	byPkg   avl.Tree // code bot realm path -> name
	byOwner avl.Tree // owner address -> number of no-code bots
)

// Register enters the calling realm's bot under name. Call it from your bot
// realm's init:
//
//	func init(cur realm) { rumble.Register(cross(cur), "mybot", &Bot{}) }
//
// Each realm can register one bot.
func Register(cur realm, name string, bot trails.Bot) {
	registerCode(cur, name, bot, "")
}

// RegisterTest registers a bot that misbehaves on purpose, to show what the
// referee does with it. It plays like any bot but is listed on the referee
// page instead of the ladder.
func RegisterTest(cur realm, name string, bot trails.Bot) {
	registerCode(cur, name, bot, "")
	mustBot(name).Kind = KindTest
}

// RegisterCopy is Register for a bot whose code started as a copy of another
// bot. The parent is shown in the family tree as declared by the author.
func RegisterCopy(cur realm, name string, bot trails.Bot, parent string) {
	mustBot(parent)
	registerCode(cur, name, bot, parent)
}

func registerCode(cur realm, name string, bot trails.Bot, parent string) {
	pkg := cur.Previous().PkgPath()
	if pkg == "" {
		panic("a coded bot must be registered by its realm, from its init. To build a bot without code, use CreateBot")
	}
	if bot == nil {
		panic("the bot is nil")
	}
	if byPkg.Has(pkg) {
		panic("this realm already has a bot: " + byPkg.Get(pkg).(string))
	}
	e := newEntry(name, KindCode, deployerOf(pkg))
	e.PkgPath = pkg
	e.Bot = bot
	e.Parent = parent
	e.Declared = parent != ""
	bots.Set(name, e)
	byPkg.Set(pkg, name)
	chain.Emit("BotRegistered", "name", name, "kind", KindCode, "pkgpath", pkg)
}

// deployerOf names the owner of a coded bot. When the realm lives under an
// address namespace (gno.land/r/<address>/...), only that address could have
// deployed it, so the path itself is the proof and no caller is trusted. Under
// a registered name, only the name's owner can deploy, and the bot registers
// from its init, which runs in the deployer's own transaction, so the
// transaction's signer is the deployer.
func deployerOf(pkg string) address {
	parts := strings.Split(pkg, "/")
	if len(parts) > 2 {
		if a := address(parts[2]); a.IsValid() {
			return a
		}
	}
	return unsafe.OriginCaller()
}

// CreateBot builds a no-code bot. style is balanced, aggressive, cautious or
// hugger; risk is 0 (careful) to 10 (reckless); turn is none, left or right.
// The caller owns the bot and can re-tune it with TuneBot.
func CreateBot(cur realm, name, style string, risk int, turn string) {
	owner := cur.Previous().Address()
	s := parseSettings(style, risk, turn)
	createTuned(owner, name, s, "")
}

// CopyBot creates a no-code bot with the same settings as an existing
// no-code bot, recorded as its child in the family tree. Tune it afterwards.
func CopyBot(cur realm, name, parent string) {
	p := mustBot(parent)
	if p.Kind == KindCode || p.Kind == KindTest {
		panic(parent + " is a coded bot: copy its source code instead, then register it with RegisterCopy")
	}
	createTuned(cur.Previous().Address(), name, p.Settings, parent)
}

// TuneBot changes a no-code bot's settings. Only its owner can do this. Its
// rating and record stay.
func TuneBot(cur realm, name, style string, risk int, turn string) {
	e := mustBot(name)
	if e.Kind != KindTuned {
		panic(name + " is not a no-code bot you can tune")
	}
	if e.Owner != cur.Previous().Address() {
		panic("only the owner of " + name + " can tune it")
	}
	e.Settings = parseSettings(style, risk, turn)
	e.Bot = trails.Tuned{S: e.Settings}
	chain.Emit("BotTuned", "name", name, "settings", e.Settings.String())
}

func createTuned(owner address, name string, s trails.Settings, parent string) {
	n := 0
	if v := byOwner.Get(owner.String()); v != nil {
		n = v.(int)
	}
	if n >= MaxTunedPerOwner {
		panic("you already have the maximum of 3 no-code bots: tune one of them instead")
	}
	e := newEntry(name, KindTuned, owner)
	e.Settings = s
	e.Bot = trails.Tuned{S: s}
	e.Parent = parent
	bots.Set(name, e)
	byOwner.Set(owner.String(), n+1)
	chain.Emit("BotCreated", "name", name, "settings", s.String(), "parent", parent)
}

func newEntry(name, kind string, owner address) *Entry {
	if msg := checkName(name); msg != "" {
		panic(msg)
	}
	return &Entry{
		Name:   name,
		Kind:   kind,
		Owner:  owner,
		Elo:    trails.StartElo,
		Best:   trails.StartElo,
		Joined: runtime.ChainHeight(),
	}
}

func checkName(s string) string {
	if len(s) < 3 || len(s) > 20 {
		return "a bot name needs 3 to 20 characters"
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return "a bot name can only use a-z, 0-9 and -"
		}
	}
	if bots.Has(s) {
		return "the bot name " + s + " is already taken"
	}
	return ""
}

func parseSettings(style string, risk int, turn string) trails.Settings {
	st, ok := trails.ParseStyle(strings.ToLower(strings.TrimSpace(style)))
	if !ok {
		panic("style must be balanced, aggressive, cautious or hugger")
	}
	s := trails.Settings{Style: st, Risk: risk}
	switch strings.ToLower(strings.TrimSpace(turn)) {
	case "", "none":
		s.Turn = trails.TurnNone
	case "left":
		s.Turn = trails.TurnLeft
	case "right":
		s.Turn = trails.TurnRight
	default:
		panic("turn must be none, left or right")
	}
	if msg := s.Validate(); msg != "" {
		panic(msg)
	}
	return s
}

// GetBot returns a registered bot, or nil. Other realms can read it but
// not change it: Gno makes another realm's objects read-only.
func GetBot(name string) *Entry {
	v := bots.Get(name)
	if v == nil {
		return nil
	}
	return v.(*Entry)
}

// BotsOf returns the names of the ladder bots that addr owns, in name
// order: no-code bots it created and coded bots it deployed. Test bots are
// left out. Other apps can call it to check that someone plays Realm Rumble,
// for example to award a stamp or a badge of their own.
func BotsOf(addr address) []string {
	var out []string
	bots.Iterate("", "", func(_ string, v any) bool {
		if e := v.(*Entry); e.Owner == addr && e.Kind != KindTest {
			out = append(out, e.Name)
		}
		return false
	})
	return out
}

// HasPlayed reports whether addr owns a ladder bot that has played at least
// one finished match. It is the check other apps should use for "has really
// played", since creating a bot alone costs nothing but a signature.
func HasPlayed(addr address) bool {
	played := false
	bots.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		if e.Owner == addr && e.Kind != KindTest && e.Wins+e.Losses+e.Draw > 0 {
			played = true
			return true
		}
		return false
	})
	return played
}

func mustBot(name string) *Entry {
	v := bots.Get(name)
	if v == nil {
		panic("there is no bot called " + name)
	}
	return v.(*Entry)
}

func init(cur realm) {
	self = webPath(cur.PkgPath())
	// two no-code house bots, so the ladder is never empty
	house := func(name string, s trails.Settings) {
		e := newEntry(name, KindHouse, cur.Address())
		e.Settings = s
		e.Bot = trails.Tuned{S: s}
		bots.Set(name, e)
	}
	house("hunter", trails.Settings{Style: trails.Aggressive, Risk: 6, Turn: trails.TurnLeft})
	house("turtle", trails.Settings{Style: trails.Cautious, Risk: 2, Turn: trails.TurnRight})
}
