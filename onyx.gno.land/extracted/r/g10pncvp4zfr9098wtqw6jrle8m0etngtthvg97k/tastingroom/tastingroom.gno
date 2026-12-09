// Package tastingroom is the public registry of realm menus for Taster.
//
// A realm registers its own menu by crossing in:
//
//	func PublishMenu(cur realm) { tastingroom.Register(cross(cur), Menu()) }
//
// Register refuses a menu whose realm line names any realm but the caller, so
// nobody can publish a menu on someone else's behalf. Every version is kept,
// up to MaxVersions. Render builds the gnoweb pages from chain state.
package tastingroom

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/menu"
)

const (
	// MaxVersions is how many menu versions are kept per realm; older ones
	// are dropped first.
	MaxVersions = 10
	// PageSize is how many realms one index page lists.
	PageSize = 20
)

// listing is one realm's entry in the registry.
type listing struct {
	versions []string // canonical menu texts, oldest first
	height   int64    // block height of the latest version
}

var menus avl.Tree // realm path -> *listing

// Register stores the calling realm's menu. It panics if the caller is not a
// realm, if the text does not parse, or if the menu is for another realm.
// Registering the same text twice is a no-op.
func Register(cur realm, menuText string) {
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("tastingroom: only a realm can register its menu")
	}
	m, err := menu.Parse(menuText)
	if err != nil {
		panic("tastingroom: " + err.Error())
	}
	if m.Realm != caller.PkgPath() {
		panic("tastingroom: this menu is for " + m.Realm + ", but " + caller.PkgPath() + " is registering it")
	}

	text := m.String()
	l := get(m.Realm)
	if l == nil {
		l = &listing{}
		menus.Set(m.Realm, l)
	}
	if n := len(l.versions); n > 0 && l.versions[n-1] == text {
		return
	}
	l.versions = append(l.versions, text)
	if len(l.versions) > MaxVersions {
		l.versions = l.versions[len(l.versions)-MaxVersions:]
	}
	l.height = runtime.ChainHeight()
	chain.Emit("MenuRegistered", "realm", m.Realm, "version", m.Version)
}

// MenuOf returns the latest registered menu text for realm, or "".
func MenuOf(realm string) string {
	l := get(realm)
	if l == nil {
		return ""
	}
	return l.versions[len(l.versions)-1]
}

// VersionsOf returns how many menu versions are kept for realm.
func VersionsOf(realm string) int {
	if l := get(realm); l != nil {
		return len(l.versions)
	}
	return 0
}

// Count returns how many realms have registered a menu.
func Count() int { return menus.Size() }

func get(realm string) *listing {
	if v := menus.Get(realm); v != nil {
		return v.(*listing)
	}
	return nil
}

func itoa(n int) string { return strconv.Itoa(n) }
