// Package appstore is the on-chain gallery for apps built in PilotStudio. An app is an Application
// Blueprint: plain JSON that describes pages, forms and the realms they talk to. Publishing stores that
// JSON here, so anyone can read it, open it in the Studio as their own copy, and publish their changes
// as a fork. The gallery page below is shown by gnoweb with no help from PilotStudio.
//
// What the realm guarantees: only the publisher can update or remove an app, the forking history cannot
// be faked (a fork names a parent that exists in this realm), and an account can like an app once.
package appstore2

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	maxNameLen      = 60
	maxTaglineLen   = 140
	maxRealmPathLen = 100
	maxBlueprintLen = 16000
	maxPerOwner     = 10
	maxPage         = 20
	idDigits        = 10
	// studioURL is where the gallery links to, so an app can be opened in PilotStudio from its realm page.
	studioURL = "https://pilotstudio.vercel.app"
)

// Panic messages, kept as constants so tests and clients can match them.
const (
	errName      = "name must be 1-60 characters, no control characters"
	errTagline   = "tagline must be at most 140 characters, no control characters"
	errRealmPath = "realm path must look like gno.land/r/... (at most 100 characters)"
	errBlueprint = "the app must be a JSON object of at most 16000 characters"
	errUnknown   = "unknown app"
	errOwner     = "only the publisher can do this"
	errLimit     = "you already have 10 published apps; unpublish one first"
	errOwnLike   = "you cannot like your own app"
	errLiked     = "you already liked this app"
)

// App is one published app.
type App struct {
	id        int
	owner     address
	name      string
	tagline   string
	realmPath string // the realm the app talks to, if it has one
	blueprint string // compact JSON
	forkOf    int    // 0 for an original, otherwise the id of the app this was forked from
	forks     int    // how many times it has been forked
	version   int    // 1 when published, +1 on every update
	created   int64
	updated   int64
	likes     avl.Tree // account address -> true
}

var (
	apps    avl.Tree // padded id -> *App; the padding makes key order equal id order
	byOwner avl.Tree // owner address + ":" + padded id -> id, so one owner's apps are one key range
	lastID  int
)

// Publish adds an app to the gallery and returns its id. realmPath may be empty for an app with no realm.
func Publish(cur realm, name, tagline, realmPath, blueprint string) int {
	owner := cur.Previous().Address()
	a := add(owner, name, tagline, realmPath, blueprint, 0)
	emit("AppPublished", "id", strconv.Itoa(a.id), "owner", owner.String(), "name", a.name)
	return a.id
}

// Fork publishes your own version of an existing app. The new app keeps the parent's realm path and is
// linked to it, and the parent's fork count goes up.
func Fork(cur realm, parentID int, name, tagline, blueprint string) int {
	parent := get(parentID)
	if parent == nil {
		panic(errUnknown)
	}
	owner := cur.Previous().Address()
	a := add(owner, name, tagline, parent.realmPath, blueprint, parent.id)
	parent.forks++
	emit("AppForked", "id", strconv.Itoa(a.id), "parent", strconv.Itoa(parent.id), "owner", owner.String())
	return a.id
}

// Update replaces the name, tagline and app of one of your apps and raises its version.
func Update(cur realm, id int, name, tagline, blueprint string) {
	a := get(id)
	if a == nil {
		panic(errUnknown)
	}
	if cur.Previous().Address() != a.owner {
		panic(errOwner)
	}
	name, tagline = checkText(name, tagline)
	checkBlueprint(blueprint)
	a.name = name
	a.tagline = tagline
	a.blueprint = blueprint
	a.version++
	a.updated = time.Now().Unix()
	emit("AppUpdated", "id", strconv.Itoa(id), "version", strconv.Itoa(a.version))
}

// Unpublish removes one of your apps. Forks of it stay, and keep a note that the original is gone.
func Unpublish(cur realm, id int) {
	a := get(id)
	if a == nil {
		panic(errUnknown)
	}
	if cur.Previous().Address() != a.owner {
		panic(errOwner)
	}
	apps.Remove(padID(id))
	byOwner.Remove(ownerKey(a.owner, id))
	emit("AppUnpublished", "id", strconv.Itoa(id))
}

// Like gives an app one like from your account.
func Like(cur realm, id int) {
	a := get(id)
	if a == nil {
		panic(errUnknown)
	}
	who := cur.Previous().Address()
	if who == a.owner {
		panic(errOwnLike)
	}
	if a.likes.Has(who.String()) {
		panic(errLiked)
	}
	a.likes.Set(who.String(), true)
	emit("AppLiked", "id", strconv.Itoa(id), "by", who.String())
}

// AppCount returns how many apps are published.
func AppCount() int {
	return apps.Size()
}

// LatestJSON returns the newest apps (up to 20) as a JSON array, without the apps themselves.
func LatestJSON() string {
	return ListJSON(0, maxPage)
}

// ListJSON returns a page of apps, newest first, as a JSON array, without the apps themselves. Skip
// `offset` apps and return at most `count` (never more than 20).
func ListJSON(offset, count int) string {
	if offset < 0 {
		offset = 0
	}
	if count > maxPage {
		count = maxPage
	}
	out := "["
	n := 0
	// An empty tree is answered here: the tree's offset walk is not meant to be called on one.
	if count > 0 && offset < apps.Size() {
		apps.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
			if n > 0 {
				out += ","
			}
			out += summaryJSON(v.(*App))
			n++
			return false
		})
	}
	return out + "]"
}

// OwnerJSON returns one account's apps, newest first, as a JSON array, without the apps themselves.
func OwnerJSON(owner string) string {
	out := "["
	n := 0
	// Every key of this owner starts with "<owner>:", and ";" is the next character after ":".
	byOwner.ReverseIterate(owner+":", owner+";", func(_ string, v any) bool {
		if a := get(v.(int)); a != nil {
			if n > 0 {
				out += ","
			}
			out += summaryJSON(a)
			n++
		}
		return false
	})
	return out + "]"
}

// AppJSON returns one app with its full blueprint (as a string), or null if there is no such app.
func AppJSON(id int) string {
	a := get(id)
	if a == nil {
		return "null"
	}
	s := summaryJSON(a)
	return s[:len(s)-1] + `,"blueprint":` + jsonString(a.blueprint) + "}"
}

// Render shows the gallery. "3" or "app/3" shows one app.
func Render(path string) string {
	path = strings.TrimPrefix(path, "app/")
	if path == "" {
		return renderGallery()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# Not found\n\n[Back to the gallery](:)\n"
	}
	return renderApp(id)
}

// ---- pages --------------------------------------------------------------

func renderGallery() string {
	out := "# App gallery\n\nApps built in PilotStudio and published on Gno. " + strconv.Itoa(apps.Size()) + " published.\n\n"
	if apps.Size() == 0 {
		return out + "_Nothing here yet. Open an app in PilotStudio and choose **Publish**._\n"
	}
	apps.ReverseIterateByOffset(0, maxPage, func(_ string, v any) bool {
		a := v.(*App)
		out += "### [" + escape(a.name) + "](:app/" + strconv.Itoa(a.id) + ")\n\n"
		if a.tagline != "" {
			out += escape(a.tagline) + "\n\n"
		}
		out += facts(a) + "\n\n"
		return false
	})
	return out
}

func renderApp(id int) string {
	a := get(id)
	if a == nil {
		return "# App not found\n\nIt was never published, or its publisher removed it.\n\n[Back to the gallery](:)\n"
	}
	out := "# " + escape(a.name) + "\n\n"
	if a.tagline != "" {
		out += escape(a.tagline) + "\n\n"
	}
	out += facts(a) + "\n\n"
	out += "Published by `" + a.owner.String() + "`.\n\n"
	if a.realmPath != "" {
		out += "Built on the realm [" + escape(a.realmPath) + "](" + strings.TrimPrefix(a.realmPath, "gno.land") + ").\n\n"
	}
	if a.forkOf != 0 {
		if parent := get(a.forkOf); parent != nil {
			out += "Forked from [" + escape(parent.name) + "](:app/" + strconv.Itoa(parent.id) + ").\n\n"
		} else {
			out += "Forked from an app that has since been removed.\n\n"
		}
	}
	out += "The app itself is stored here as JSON (" + strconv.Itoa(len(a.blueprint)) + " characters). Read it with `AppJSON(" + strconv.Itoa(id) + ")`.\n\n"
	out += "[Open it in PilotStudio and make it your own](" + studioURL + "/?app=" + strconv.Itoa(id) + ")\n\n"
	return out + "[Back to the gallery](:)\n"
}

// facts is the one-line summary under an app's name.
func facts(a *App) string {
	out := "v" + strconv.Itoa(a.version) + " · " + strconv.Itoa(a.likes.Size()) + " like(s) · " + strconv.Itoa(a.forks) + " fork(s)"
	if a.forkOf != 0 {
		out += " · a fork of #" + strconv.Itoa(a.forkOf)
	}
	return out
}

// ---- internals ----------------------------------------------------------

func add(owner address, name, tagline, realmPath, blueprint string, forkOf int) *App {
	name, tagline = checkText(name, tagline)
	realmPath = strings.TrimSpace(realmPath)
	if realmPath != "" && !validRealmPath(realmPath) {
		panic(errRealmPath)
	}
	checkBlueprint(blueprint)
	if ownerCount(owner) >= maxPerOwner {
		panic(errLimit)
	}
	lastID++
	now := time.Now().Unix()
	a := &App{id: lastID, owner: owner, name: name, tagline: tagline, realmPath: realmPath, blueprint: blueprint, forkOf: forkOf, version: 1, created: now, updated: now}
	apps.Set(padID(a.id), a)
	byOwner.Set(ownerKey(owner, a.id), a.id)
	return a
}

func get(id int) *App {
	v := apps.Get(padID(id)) // nil when there is no such key
	if v == nil {
		return nil
	}
	return v.(*App)
}

func ownerCount(owner address) int {
	n := 0
	byOwner.Iterate(owner.String()+":", owner.String()+";", func(_ string, _ any) bool {
		n++
		return false
	})
	return n
}

// padID makes ids sort as text in the same order as they sort as numbers: 7 -> "0000000007".
func padID(id int) string {
	s := strconv.Itoa(id)
	if len(s) >= idDigits {
		return s
	}
	return strings.Repeat("0", idDigits-len(s)) + s
}

func ownerKey(owner address, id int) string {
	return owner.String() + ":" + padID(id)
}

func checkText(name, tagline string) (string, string) {
	name = strings.TrimSpace(name)
	tagline = strings.TrimSpace(tagline)
	if name == "" || len(name) > maxNameLen || !cleanLine(name) {
		panic(errName)
	}
	if len(tagline) > maxTaglineLen || !cleanLine(tagline) {
		panic(errTagline)
	}
	return name, tagline
}

// checkBlueprint is a cheap guard, not a parser: the Studio validates the app in full when it opens it.
func checkBlueprint(s string) {
	if len(s) < 2 || len(s) > maxBlueprintLen || s[0] != '{' || s[len(s)-1] != '}' || !cleanLine(s) {
		panic(errBlueprint)
	}
}

func validRealmPath(s string) bool {
	if len(s) > maxRealmPathLen || !strings.HasPrefix(s, "gno.land/r/") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '/' || c == '.' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

func summaryJSON(a *App) string {
	return `{"id":` + strconv.Itoa(a.id) +
		`,"owner":` + jsonString(a.owner.String()) +
		`,"name":` + jsonString(a.name) +
		`,"description":` + jsonString(a.tagline) +
		`,"realmPath":` + jsonString(a.realmPath) +
		`,"forkOf":` + strconv.Itoa(a.forkOf) +
		`,"forks":` + strconv.Itoa(a.forks) +
		`,"likes":` + strconv.Itoa(a.likes.Size()) +
		`,"version":` + strconv.Itoa(a.version) +
		`,"size":` + strconv.Itoa(len(a.blueprint)) +
		`,"updated":` + strconv.FormatInt(a.updated, 10) + `}`
}

// cleanLine rejects control characters (and DEL), so a value can sit on one line and inside JSON.
func cleanLine(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanLine. ReplaceAll keeps this fast
// for a 16000-character app; building the result one character at a time would be quadratic.
func jsonString(s string) string {
	return `"` + strings.ReplaceAll(strings.ReplaceAll(s, `\`, `\\`), `"`, `\"`) + `"`
}
