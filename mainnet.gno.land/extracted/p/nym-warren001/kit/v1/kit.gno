// Package kit is the contract between the Warren world and the rooms players
// deploy. A room is a realm that registers a handler with the world; for every
// command addressed to it, the world calls that handler with a Ctx, checks the
// Reply against the limits below, and copies its primitives into the world's
// own records. A room never touches world state directly.
//
// kit holds no state and invokes no callbacks, so a room cannot launder
// authority through it (interrealm v2 §4.4, the "Apply class").
package kit

import (
	"chain/markdown"
	"strings"
)

// Version of the room contract.
const Version = "v1"

// WorldPrefix is the package-path prefix of every Warren world realm,
// including successors (world/v2, ...). Check refuses any other caller.
const WorldPrefix = "gno.land/r/nym-warren001/world/"

// Limits the world enforces on every Reply and registration.
const (
	MaxLines     = 8    // lines per reply
	MaxLineLen   = 280  // bytes per line; a longer line is cut here, mid-word, so keep lines shorter
	MaxEchoes    = 2    // lines per reply that the others in the room hear (Reply.Echo)
	MaxEchoLen   = 140  // bytes per echo line; a longer one is cut here, mid-word
	MaxGrants    = 3    // new items per reply
	MaxTakes     = 3    // consumed items per reply
	MaxFlagSets  = 4    // flag changes per reply
	MaxFlags     = 8    // stored flags per player per room
	MaxFlagKey   = 16   // bytes
	MaxFlagVal   = 64   // bytes
	MaxSceneSets = 4    // scene-state changes per reply
	MaxDescribe  = 1024 // bytes a describe func may return; more aborts the command (see below)
	MaxKind      = 16   // item kind, e.g. "key"
	MaxItemName  = 32   // item display name, e.g. "brass key" (see Reply.Give)
	MaxItemNote  = 140  // item examine text
	MaxExitName  = 16   // exit name, e.g. "north" or "trapdoor"
	MaxTitle     = 48
	MaxBlurb     = 600
	MaxVerbs     = 16
	MaxVerbLen   = 16
)

// A describe func's text is split at line breaks ("\n") into at most
// MaxLines lines, each cleaned and cut to MaxLineLen bytes. A describe func
// that returns more than MaxDescribe bytes aborts the command that asked
// for it: every look in the room, and every arrival, fails until it is
// fixed or the room is unlisted. A reply that breaks a limit the world
// enforces (Validate) aborts the whole command the same way, so test a
// room's replies with kittest before deploying it.

// ItemRef identifies an item the player holds. Its authority is the world's
// provenance record for Serial, never this struct: a room can build any
// ItemRef literal it likes, and the world ignores it unless the serial is one
// the command actually named.
type ItemRef struct {
	Serial uint64
	Issuer string // package path of the room realm that minted it
	Kind   string
	Name   string
}

// Grant asks the world to mint a new item. The world stamps the issuer with
// the room's own package path; a room cannot mint items in another's name.
type Grant struct {
	Kind string // short tag, [a-z0-9-], e.g. "feather"
	Name string // display name, e.g. "silver feather"
	Note string // shown by "examine"
}

// Spec is what a room tells the world when it registers or updates itself.
type Spec struct {
	Owner address // may Dig exits from this room and claim its tips
	Title string
	Blurb string // public description shown to ghosts and on gnoweb
	Scene string // scene spec, see gno.land/p/nym-warren001/scene/v1
	Verbs string // comma-separated verbs the room handles; include "go" to gate movement
}

// Ctx is everything the world tells a room about one command. The slices are
// fresh copies allocated by the world for this call; they are read-only to
// the room.
type Ctx struct {
	World   string    // package path of the world realm invoking the handler
	Room    string    // package path of the room being addressed
	Actor   address   // the player's master address
	Name    string    // the player's display name
	Verb    string    // canonical verb, lowercase
	Args    []string  // lowercase words after the verb, articles removed
	Raw     string    // the command as typed (cleaned, at most 200 bytes)
	Items   []ItemRef // held items the command named (Takes must come from here)
	Held    []ItemRef // everything the player holds
	Flags   []string  // this player's flags in this room, "key=value"
	Scene   []string  // this room's scene state, "prop=state"
	Exits   []string  // this room's exits
	Visits  int       // times this player has entered this room
	Height  int64     // block height
	Agent   bool      // the player is a declared AI resident
	Session bool      // the command was signed by a session key
}

// Reply is a room's answer. The world validates it with Validate, then applies
// it: prints Lines, writes Echoes to the room's log for the others there,
// burns Takes, mints Grants, stores Flags and Scene state, records Solved,
// and finally moves the player through Move.
type Reply struct {
	Lines  []string // what the player sees
	Echoes []string // what everyone else in the room hears, as the room's words (see Echo)
	Move   string   // exit to move the player through; must be in Ctx.Exits
	Grants []Grant  // items to mint for the player
	Takes  []uint64 // serials to consume; each must be in Ctx.Items
	Flags  []string // "key=value" sets, "key=" clears
	Scene  []string // "prop=state" room-wide scene changes
	Solved bool     // the player solved this room (counted once per player)
}

// Check panics unless the handler is being invoked by a Warren world for this
// very room. Every handler and describe func should call it first:
//
//	func handle(cur realm, ctx kit.Ctx) kit.Reply {
//		kit.Check(ctx, cur)
//		...
//	}
//
// rlm must be the handler's own live cur. Check guards against a confused
// deputy: another realm calling an exported wrapper of the handler, or a
// world asking this room to act for a different room.
func Check(ctx Ctx, rlm realm) {
	if !rlm.IsCurrent() {
		panic("kit: Check needs the handler's live cur")
	}
	prev := rlm.Previous().PkgPath()
	if !strings.HasPrefix(prev, WorldPrefix) {
		panic("kit: handler invoked by " + quote(prev) + ", not a Warren world")
	}
	if ctx.World != prev {
		panic("kit: ctx.World " + quote(ctx.World) + " is not the caller " + quote(prev))
	}
	if ctx.Room != rlm.PkgPath() {
		panic("kit: ctx.Room " + quote(ctx.Room) + " is not this room " + quote(rlm.PkgPath()))
	}
}

// --- Ctx helpers -----------------------------------------------------------

// Arg returns the i-th argument word, or "".
func (c Ctx) Arg(i int) string {
	if i < 0 || i >= len(c.Args) {
		return ""
	}
	return c.Args[i]
}

// Rest returns all argument words joined by single spaces.
func (c Ctx) Rest() string { return strings.Join(c.Args, " ") }

// Is reports whether the verb is verb and every word appears in Args.
//
//	if ctx.Is("pull", "lever") { ... }
func (c Ctx) Is(verb string, words ...string) bool {
	if c.Verb != verb {
		return false
	}
	for _, w := range words {
		if !hasWord(c.Args, w) {
			return false
		}
	}
	return true
}

// Mentions reports whether any of the words appears in Args.
func (c Ctx) Mentions(words ...string) bool {
	for _, w := range words {
		if hasWord(c.Args, w) {
			return true
		}
	}
	return false
}

// Flag returns this player's value for key in this room, or "".
func (c Ctx) Flag(key string) string { return lookup(c.Flags, key) }

// HasFlag reports whether key is set to a non-empty value.
func (c Ctx) HasFlag(key string) bool { return c.Flag(key) != "" }

// State returns the room-wide scene state of prop, or "" if never set.
func (c Ctx) State(prop string) string { return lookup(c.Scene, prop) }

// HasExit reports whether the room currently has an exit named dir.
func (c Ctx) HasExit(dir string) bool { return hasWord(c.Exits, dir) }

// Has reports whether the player holds an item of kind from issuer.
// An empty issuer matches any issuer; an empty kind matches any kind.
func (c Ctx) Has(issuer, kind string) bool {
	_, ok := find(c.Held, issuer, kind)
	return ok
}

// Named returns the first item of kind (any issuer) the command named.
func (c Ctx) Named(kind string) (ItemRef, bool) { return find(c.Items, "", kind) }

// NamedFrom returns the first item of kind from issuer the command named.
func (c Ctx) NamedFrom(issuer, kind string) (ItemRef, bool) {
	return find(c.Items, issuer, kind)
}

// --- Reply builders ----------------------------------------------------------
//
// Builders take and return Reply by value and never share backing arrays
// between the input and the result, so a base reply can be reused safely.

// Say returns a Reply with the given lines.
func Say(lines ...string) Reply { return Reply{Lines: cloneS(lines)} }

// Unknown is the conventional reply for a verb a room does not understand.
func Unknown(ctx Ctx) Reply {
	if ctx.Verb == "" {
		return Say("Nothing happens.")
	}
	return Say("You can't " + ctx.Verb + " here.")
}

// Then appends lines.
func (r Reply) Then(lines ...string) Reply {
	r.Lines = append(cloneS(r.Lines), lines...)
	return r
}

// Echo adds lines that everyone else in the room hears, in the room's own
// voice: the world writes each into the room's log, and the others there
// read it before the output of their next command (and on the room's page),
// marked as the room's and never as anyone's speech. The player who acted
// sees Lines instead, so a room tells the same moment twice:
//
//	return kit.Say("You pull the lever. The wheel groans into motion.").
//		Echo(ctx.Name + " pulls the lever. The wheel groans into motion.")
//
// At most MaxEchoes lines, cleaned and cut to MaxEchoLen bytes like Lines.
// Each is stored in the room's log, a ring that keeps the last few things
// said and done there, at the storage deposit of the player who acted.
func (r Reply) Echo(lines ...string) Reply {
	r.Echoes = append(cloneS(r.Echoes), lines...)
	return r
}

// Go moves the player through exit after the reply is applied.
func (r Reply) Go(exit string) Reply {
	r.Move = exit
	return r
}

// Give mints an item for the player, issued by this room. kind is a word
// (IsWord, at most MaxKind bytes); name, at most MaxItemName bytes, and
// note, at most MaxItemNote, must be clean already (Clean returns them
// unchanged), or the world refuses the whole command (Validate). The world
// does not announce a grant: say it in Lines.
func (r Reply) Give(kind, name, note string) Reply {
	g := make([]Grant, len(r.Grants), len(r.Grants)+1)
	copy(g, r.Grants)
	r.Grants = append(g, Grant{Kind: kind, Name: name, Note: note})
	return r
}

// Take consumes a named item.
func (r Reply) Take(item ItemRef) Reply {
	t := make([]uint64, len(r.Takes), len(r.Takes)+1)
	copy(t, r.Takes)
	r.Takes = append(t, item.Serial)
	return r
}

// Set stores key=value for this player in this room.
func (r Reply) Set(key, value string) Reply {
	r.Flags = append(cloneS(r.Flags), key+"="+value)
	return r
}

// Clear removes key for this player in this room.
func (r Reply) Clear(key string) Reply {
	r.Flags = append(cloneS(r.Flags), key+"=")
	return r
}

// Show changes the room-wide scene state of prop.
func (r Reply) Show(prop, state string) Reply {
	r.Scene = append(cloneS(r.Scene), prop+"="+state)
	return r
}

// Solve marks the room solved for this player.
func (r Reply) Solve() Reply {
	r.Solved = true
	return r
}

// --- Validation --------------------------------------------------------------

// Validate returns "" if r is a legal answer to ctx, or the first problem
// found. The world calls it on every reply and refuses (aborting the whole
// transaction) on any problem; rooms can call it in tests. Scene props and
// states are validated by the world against the room's scene spec.
func Validate(r Reply, ctx Ctx) string {
	if len(r.Lines) > MaxLines {
		return "too many lines"
	}
	if len(r.Echoes) > MaxEchoes {
		return "too many echoes"
	}
	if r.Move != "" && !hasWord(ctx.Exits, r.Move) {
		return "move through an exit this room does not have: " + quote(r.Move)
	}
	if len(r.Grants) > MaxGrants {
		return "too many grants"
	}
	for _, g := range r.Grants {
		if !IsWord(g.Kind, MaxKind) {
			return "bad item kind " + quote(g.Kind)
		}
		if n := Clean(g.Name, MaxItemName); n == "" || n != g.Name {
			return "bad item name " + quote(g.Name)
		}
		if Clean(g.Note, MaxItemNote) != g.Note {
			return "bad item note"
		}
	}
	if len(r.Takes) > MaxTakes {
		return "too many takes"
	}
	for i, s := range r.Takes {
		if !hasSerial(ctx.Items, s) {
			return "take of an item the command did not name"
		}
		for _, t := range r.Takes[:i] {
			if t == s {
				return "duplicate take"
			}
		}
	}
	if len(r.Flags) > MaxFlagSets {
		return "too many flag changes"
	}
	for _, f := range r.Flags {
		k, v, ok := strings.Cut(f, "=")
		if !ok || !IsWord(k, MaxFlagKey) || Clean(v, MaxFlagVal) != v {
			return "bad flag " + quote(f)
		}
	}
	if len(r.Scene) > MaxSceneSets {
		return "too many scene changes"
	}
	for _, s := range r.Scene {
		k, v, ok := strings.Cut(s, "=")
		if !ok || !IsWord(k, 12) || !IsWord(v, 12) {
			return "bad scene change " + quote(s)
		}
	}
	return ""
}

// IsWord reports whether s is 1..max bytes of [a-z0-9_-] starting with a
// letter or digit.
func IsWord(s string, max int) bool {
	return markdown.MatchCharsetN(s, digitLo, lowerHi, digitLo|dashLo, lowerHi|underHi, 1, max)
}

// Byte classes for markdown.MatchCharsetN, a native matcher: lo bit i
// stands for byte i (0-63), hi bit i for byte 64+i. IsWord and Clean's fast
// path use it instead of a loop over the bytes, because an interpreted loop
// costs a few thousand gas a byte on gno.land.
const (
	digitLo uint64 = 0x03ff000000000000 // '0' .. '9'
	dashLo  uint64 = 1 << 45            // '-'
	lowerHi uint64 = 0x07fffffe00000000 // 'a' .. 'z'
	underHi uint64 = 1 << 31            // '_'
	printLo uint64 = 0xffffffff00000000 // ' ' .. '?'
	graphLo uint64 = 0xfffffffe00000000 // '!' .. '?'
	printHi uint64 = 0x7fffffffffffffff // '@' .. '~'
)

// Clean removes control characters (including newlines) and bidi overrides,
// trims surrounding space, and truncates to at most max bytes on a rune
// boundary (mid-word: it does not look for a space).
func Clean(s string, max int) string {
	// Text that is clean already, nearly all of it, comes back as it is.
	// Building a new string rune by rune below costs some 30k gas a byte on
	// gno.land; printable ASCII is checked by a native (nothing per byte),
	// and other text by a loop that only looks (some 2.5k gas a rune).
	if len(s) <= max {
		if s != "" && s[len(s)-1] != ' ' && markdown.MatchCharsetN(s, graphLo, printHi, printLo, printHi, 1, max) {
			return s
		}
		// The VM's own conversion turns each invalid UTF-8 byte into U+FFFD,
		// as the loop below would.
		if string([]rune(s)) == s && strings.TrimSpace(s) == s {
			clean := true
			for _, r := range s {
				if r >= ' ' && r < 0x7f {
					continue
				}
				if r < 0xa0 || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
					clean = false
					break
				}
			}
			if clean {
				return s
			}
		}
	}
	// Longer text whose first max bytes are printable ASCII is cut there:
	// the loop below would keep exactly those bytes, at some 27k gas each
	// (a 288-byte line cut to 280 cost 8M gas; this costs 20k).
	if len(s) > max && max > 0 && markdown.MatchCharsetN(s[:max], printLo, printHi, printLo, printHi, max, max) {
		return strings.TrimSpace(s[:max])
	}
	var b strings.Builder
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) ||
			(r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
			continue
		}
		if b.Len()+len(string(r)) > max {
			break
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
}

// --- internals ---------------------------------------------------------------

func hasWord(xs []string, w string) bool {
	for _, x := range xs {
		if x == w {
			return true
		}
	}
	return false
}

func hasSerial(items []ItemRef, s uint64) bool {
	for _, it := range items {
		if it.Serial == s {
			return true
		}
	}
	return false
}

func find(items []ItemRef, issuer, kind string) (ItemRef, bool) {
	for _, it := range items {
		if (issuer == "" || it.Issuer == issuer) && (kind == "" || it.Kind == kind) {
			return it, true
		}
	}
	return ItemRef{}, false
}

func lookup(kvs []string, key string) string {
	for _, kv := range kvs {
		if k, v, ok := strings.Cut(kv, "="); ok && k == key {
			return v
		}
	}
	return ""
}

func cloneS(xs []string) []string {
	out := make([]string, len(xs))
	copy(out, xs)
	return out
}

// quote puts s in double quotes, cut to at most 64 bytes on a rune
// boundary, for a message.
func quote(s string) string {
	if len(s) > 64 {
		n := 64
		for n > 0 && s[n]&0xc0 == 0x80 { // a continuation byte: step back to the rune's start
			n--
		}
		s = s[:n] + "..."
	}
	return "\"" + s + "\""
}
