// Package heistkit is the level SDK for Tavern Heist: caller-to-player identity,
// instance keys, the wax-seal trophy generator, the cellar map and sanitized
// markdown helpers. It holds no state.
package heistkit

import "strings"

// PlayerOf maps the immediate caller of a level (its pkgpath and address, as read
// from cur.Previous()) to the player it acts for.
//
//   - an EOA (pkgpath "") is itself
//   - a realm at gno.land/r/<g1addr>/... acts for <g1addr>, and so do its
//     cur.Sub identities (gno.land/r/<g1addr>/...#sub)
//   - a MsgRun script at gno.land/e/<g1addr>/run acts for <g1addr>
//
// On gno.land only <g1addr> itself may deploy under r/<g1addr>/, so the mapping
// cannot be forged. Realms under registered names are not attributed (ok=false).
func PlayerOf(pkgPath string, addr address) (player address, ok bool) {
	if pkgPath == "" {
		return addr, addr.IsValid()
	}
	if i := strings.IndexByte(pkgPath, '#'); i >= 0 {
		pkgPath = pkgPath[:i]
	}
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 4 || (parts[1] != "r" && parts[1] != "e") {
		return "", false
	}
	ns := address(parts[2])
	if !ns.IsValid() {
		return "", false
	}
	return ns, true
}

// InstanceSubpath is the cur.Sub path of a player's instance treasury.
func InstanceSubpath(player address) string {
	return "inst/" + player.String()
}

// WebPath turns a pkgpath into the gnoweb-relative link ("gno.land/r/x" -> "/r/x").
func WebPath(pkgPath string) string {
	if i := strings.IndexByte(pkgPath, '/'); i >= 0 {
		return pkgPath[i:]
	}
	return "/" + pkgPath
}

// MustPlayer is PlayerOf for level entry points: it panics with a helpful
// message when the caller can't be attributed to a player.
func MustPlayer(pkgPath string, addr address) address {
	p, ok := PlayerOf(pkgPath, addr)
	if !ok {
		panic("the Barkeep can't tell whose crew you are: deploy your realm under gno.land/r/<your g1 address>/")
	}
	return p
}
