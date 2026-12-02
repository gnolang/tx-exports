// Package world is the Spike (a) core: it stores crossing handlers that
// other realms register, and invokes them on a user's MsgCall.
package world

import (
	"strings"

	"gno.land/p/nym-warren001/spike/kit/v1"
)

// VerbFn is a crossing handler declared by a room realm.
type VerbFn func(cur realm, ctx kit.Ctx) kit.Reply

type room struct {
	path   string
	title  string
	exits  []string
	handle VerbFn
}

var (
	rooms     = map[string]*room{}
	lastLines []string // core-owned copy of the latest reply
	calls     int
	inHandler bool // re-entrancy lock while foreign code runs
)

// RegisterRoom binds a handler to the calling realm's own pkgpath.
func RegisterRoom(cur realm, title, exits string, handle VerbFn) {
	if inHandler {
		panic("world: re-entrant call while a room handler is running")
	}
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		panic("world: rooms must be registered by a realm")
	}
	path := prev.PkgPath()
	if !strings.HasPrefix(path, "gno.land/r/") {
		panic("world: rooms must be /r/ realms")
	}
	if handle == nil {
		panic("world: nil handler")
	}
	if _, ok := rooms[path]; ok {
		panic("world: room already registered: " + path)
	}
	ex := []string{}
	if exits != "" {
		for _, e := range strings.Split(exits, ",") {
			ex = append(ex, strings.TrimSpace(e))
		}
	}
	rooms[path] = &room{path: path, title: title, exits: ex, handle: handle}
}

// Do is the user entrypoint: invoke a room's verb.
func Do(cur realm, roomPath, verb string) string {
	if inHandler {
		panic("world: re-entrant call while a room handler is running")
	}
	if !cur.Previous().IsUserCall() {
		panic("world: Do must be called directly by a user")
	}
	r, ok := rooms[roomPath]
	if !ok {
		panic("world: unknown room " + roomPath)
	}
	ctx := kit.Ctx{
		Actor: cur.Previous().Address().String(),
		Room:  r.path,
		Verb:  verb,
	}
	inHandler = true
	rep := r.handle(cross(cur), ctx)
	inHandler = false

	// Validate, then copy primitives into fresh core-owned memory.
	if len(rep.Lines) > 8 {
		panic("world: too many lines")
	}
	if rep.Move != "" && !contains(r.exits, rep.Move) {
		panic("world: room tried to move player through a foreign exit: " + rep.Move)
	}
	lines := make([]string, 0, len(rep.Lines))
	for _, l := range rep.Lines {
		if len(l) > 280 {
			l = l[:280]
		}
		lines = append(lines, l)
	}
	lastLines = lines
	calls++
	return strings.Join(lines, "\n")
}

// Poke is a code-only function a malicious room might try to call back into.
func Poke(cur realm) {
	if inHandler {
		panic("world: re-entrant call while a room handler is running")
	}
	calls += 1000
}

// Calls is a read-only accessor for tests.
func Calls() int { return calls }

// LastLines returns a copy so callers can't alias core state.
func LastLines() []string {
	out := make([]string, len(lastLines))
	copy(out, lastLines)
	return out
}

func contains(xs []string, s string) bool {
	for _, x := range xs {
		if x == s {
			return true
		}
	}
	return false
}

func Render(path string) string {
	out := "# Spike world\n\n"
	for p, r := range rooms {
		out += "- " + r.title + " (`" + p + "`)\n"
	}
	return out
}
