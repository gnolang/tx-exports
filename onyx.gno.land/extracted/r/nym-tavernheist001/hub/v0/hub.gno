// Package hub is the Tavern Heist registry: levels, solves, trophies and the
// leaderboard. Levels are deliberately vulnerable; the hub is not. Only realms
// the admin registered may report solves, identity always comes from the live
// crossing frame, and every read returns copies.
package hub

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// level is the registry entry for one cask.
type level struct {
	slug   string
	title  string
	path   string
	threat string
	qc     string
	order  int
	solves int
}

// profile is one player's record.
type profile struct {
	solved *avl.Tree // slug -> int64 solve height
	last   int64     // height of the latest solve (ties break toward the earlier)
}

// heist is one entry in the recent-heists feed.
type heist struct {
	player address
	slug   string
	height int64
}

const (
	recentMax = 12
	// levelPrefix is the only namespace a level may live in (audit Y1).
	levelPrefix = "gno.land/r/nym-tavernheist001/cellar/"
	maxPathLen  = 96
)

var (
	admin    address
	levels   avl.Tree // slug -> *level
	byPath   avl.Tree // pkgpath -> slug
	profiles avl.Tree // address string -> *profile
	board    avl.Tree // rank key -> address string
	recent   []heist
)

// bootstrapAdmin receives the registry only when init sees no deployer, which
// happens under `gno test`. On chain, init's cur.Previous() is the submitting
// EOA, even on Onyx's inert submission path (docs/SPIKES.md, spike 6).
const bootstrapAdmin = address("g16rrpy3jkzf0c52pmxjue93ed7dtcjzlwemdaa3")

func init(cur realm) {
	admin = cur.Previous().Address()
	if admin == "" {
		admin = bootstrapAdmin
	}
}

// --- admin ---

func assertAdmin(cur realm) {
	if admin == "" || cur.Previous().Address() != admin {
		panic("hub: admin only")
	}
}

// RegisterLevel adds or updates a cask. pkgPath is the level realm that will
// report solves; it is the only identity the hub trusts for that slug.
func RegisterLevel(cur realm, slug, title, pkgPath, threat, quickCheck string, order int) {
	assertAdmin(cur)
	if !validSlug(slug) || !validLevelPath(pkgPath) || order < 0 || order > 99 ||
		len(title) == 0 || len(title) > 64 || len(threat) > 120 || len(quickCheck) > 32 {
		panic("hub: invalid level")
	}
	if s := byPath.Get(pkgPath); s != nil && s.(string) != slug {
		panic("hub: pkgpath already registered to another slug")
	}
	l := &level{slug: slug, title: title, path: pkgPath, threat: threat, qc: quickCheck, order: order}
	if old := levels.Get(slug); old != nil {
		prev := old.(*level)
		l.solves = prev.solves
		byPath.Remove(prev.path)
	}
	levels.Set(slug, l)
	byPath.Set(pkgPath, slug)
	chain.Emit("LevelRegistered", "slug", slug, "path", pkgPath)
}

// TransferAdmin hands the registry to a new admin.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic("hub: invalid address")
	}
	admin = newAdmin
	chain.Emit("AdminTransferred", "to", newAdmin.String())
}

// --- solves ---

// ReportSolved is called by a registered level realm when player has beaten it.
// Idempotent: a repeat report is ignored.
func ReportSolved(cur realm, player string) {
	caller := cur.Previous()
	path := caller.PkgPath()
	// Defense in depth (audit Q1): a cur.Sub identity carries "#sub" in its
	// pkgpath and an address that isn't the package's own. Refuse both shapes
	// outright rather than relying on the byPath lookup missing them.
	if path == "" || strings.ContainsRune(path, '#') || caller.Address() != chain.PackageAddress(path) {
		panic("hub: caller is not a registered level")
	}
	s := byPath.Get(path)
	if s == nil || !caller.IsCode() {
		panic("hub: caller is not a registered level")
	}
	slug := s.(string)
	addr := canonical(address(player))
	if !addr.IsValid() {
		panic("hub: invalid player")
	}
	p := profileOf(addr)
	if p.solved.Has(slug) {
		return
	}
	height := runtime.ChainHeight()
	board.Remove(rankKey(addr, p))
	p.solved.Set(slug, height)
	p.last = height
	board.Set(rankKey(addr, p), addr.String())
	levels.Get(slug).(*level).solves++

	recent = append(recent, heist{player: addr, slug: slug, height: height})
	if len(recent) > recentMax {
		recent = recent[len(recent)-recentMax:]
	}
	chain.Emit("HeistSolved", "player", addr.String(), "level", slug, "height", strconv.FormatInt(height, 10))
}

func profileOf(addr address) *profile {
	if v := profiles.Get(addr.String()); v != nil {
		return v.(*profile)
	}
	p := &profile{solved: avl.NewTree()}
	profiles.Set(addr.String(), p)
	return p
}

// rankKey orders the board: more solves first, then the earlier last solve.
func rankKey(addr address, p *profile) string {
	return pad(999-p.solved.Size(), 3) + ":" + pad64(p.last, 12) + ":" + addr.String()
}

// --- public reads: values only, never pointers into hub state ---

// Admin returns the current admin address.
func Admin() address { return admin }

// HasSolved reports whether addr has beaten the level.
func HasSolved(addr address, slug string) bool {
	v := profiles.Get(canonical(addr).String())
	return v != nil && v.(*profile).solved.Has(slug)
}

// Solves returns the slugs addr has beaten, in slug order (a fresh slice).
func Solves(addr address) []string {
	out := []string{}
	v := profiles.Get(canonical(addr).String())
	if v == nil {
		return out
	}
	v.(*profile).solved.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// Rank returns addr's 1-based leaderboard position, or 0 if unranked.
// O(log² n): binary search over the ordered board by the player's own key.
func Rank(addr address) int {
	addr = canonical(addr)
	v := profiles.Get(addr.String())
	if v == nil || v.(*profile).solved.Size() == 0 {
		return 0
	}
	key := rankKey(addr, v.(*profile))
	lo, hi := 0, board.Size()-1
	for lo <= hi {
		mid := (lo + hi) / 2
		k, _ := board.GetByIndex(mid)
		switch {
		case k == key:
			return mid + 1
		case k < key:
			lo = mid + 1
		default:
			hi = mid - 1
		}
	}
	return 0
}

// LevelPath returns the registered pkgpath for slug ("" if unknown).
func LevelPath(slug string) string {
	if v := levels.Get(slug); v != nil {
		return v.(*level).path
	}
	return ""
}

// SolveCount returns how many players have beaten slug.
func SolveCount(slug string) int {
	if v := levels.Get(slug); v != nil {
		return v.(*level).solves
	}
	return 0
}

// Players returns the number of players with at least one solve.
func Players() int { return board.Size() }

// canonical lowercases an address: bech32 is case-insensitive, profiles are
// keyed by the lowercase form (audit Q3).
func canonical(a address) address {
	return address(strings.ToLower(a.String()))
}

// validLevelPath accepts only gno.land/r/nym-tavernheist001/cellar/<name>/v<N> style paths
// in a strict charset, so the trust anchor can't carry typos or markdown.
func validLevelPath(p string) bool {
	if !strings.HasPrefix(p, levelPrefix) || len(p) > maxPathLen || len(p) == len(levelPrefix) {
		return false
	}
	for _, c := range p {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '/' || c == '_' || c == '.' || c == '-') {
			return false
		}
	}
	return !strings.Contains(p, "//") && !strings.HasSuffix(p, "/")
}

func validSlug(s string) bool {
	if len(s) == 0 || len(s) > 24 {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func pad(n, w int) string { return pad64(int64(n), w) }

func pad64(n int64, w int) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < w {
		s = "0" + s
	}
	return s
}
