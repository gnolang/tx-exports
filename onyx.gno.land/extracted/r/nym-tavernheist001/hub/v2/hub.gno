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

// Storage is kept deliberately small, because a first solve is paid for by the
// player's storage deposit. Players live in 32 buckets keyed by the last
// character of their address; a bucket is one string of lines
// "<address> <slug,slug,...>|<height of the latest solve>". A new player appends
// one line (~60 bytes) to its bucket. init creates all 32 buckets, so the
// deployer pays for the tree nodes once and no player ever does. Rank needs no
// index: byCount[k] counts players with k solves.

const (
	recentMax = 12
	maxSolves = 100 // RegisterLevel's order range bounds the level count
	// levelPrefix is the only namespace a level may live in (audit Y1).
	levelPrefix = "gno.land/r/nym-tavernheist001/cellar/"
	maxPathLen  = 96
	// bucketKeys are the bech32 data characters: every address ends in one.
	bucketKeys = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
)

var (
	admin    address
	levels   avl.Tree // slug -> *level
	byPath   avl.Tree // pkgpath -> slug
	players  avl.Tree // bucket (last address char) -> lines
	nPlayers int
	byCount  [maxSolves + 1]int // byCount[k] = players with exactly k solves
	recent   [recentMax]string  // ring of "player|slug|height"
	recentN  int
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
	for _, c := range bucketKeys {
		players.Set(string(c), "")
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
// Idempotent: a repeat report changes nothing and emits HeistRepeated.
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
	solved, _ := recordOf(addr)
	height := runtime.ChainHeight()
	for _, s := range solved {
		if s == slug {
			// A replay after a reset: no new storage, but leave a trace for indexers.
			chain.Emit("HeistRepeated", "player", addr.String(), "level", slug, "height", strconv.FormatInt(height, 10))
			return
		}
	}
	if len(solved) >= maxSolves {
		panic("hub: solve count out of range")
	}
	if len(solved) > 0 {
		byCount[len(solved)]--
	}
	if len(solved) == 0 {
		nPlayers++
	}
	solved = append(solved, slug)
	byCount[len(solved)]++
	setRecord(addr, strings.Join(solved, ",")+"|"+strconv.FormatInt(height, 10))
	levels.Get(slug).(*level).solves++

	recent[recentN%recentMax] = addr.String() + "|" + slug + "|" + strconv.FormatInt(height, 10)
	recentN++
	chain.Emit("HeistSolved", "player", addr.String(), "level", slug, "height", strconv.FormatInt(height, 10))
}

func bucketOf(a string) string { return a[len(a)-1:] }

// findLine locates "<addr> " at the start of a line in a bucket.
func findLine(bucket, a string) (start, end int) {
	for off := 0; off < len(bucket); {
		i := strings.Index(bucket[off:], a+" ")
		if i < 0 {
			return -1, -1
		}
		i += off
		if i == 0 || bucket[i-1] == '\n' {
			j := strings.IndexByte(bucket[i:], '\n')
			if j < 0 {
				return i, len(bucket)
			}
			return i, i + j
		}
		off = i + 1
	}
	return -1, -1
}

// recordOf returns the slugs a player has solved and the height of the latest.
func recordOf(addr address) (solved []string, last int64) {
	a := canonical(addr).String()
	if len(a) == 0 {
		return nil, 0
	}
	v := players.Get(bucketOf(a))
	if v == nil {
		return nil, 0
	}
	bucket := v.(string)
	start, end := findLine(bucket, a)
	if start < 0 {
		return nil, 0
	}
	return parseRecord(bucket[start+len(a)+1 : end])
}

func parseRecord(rec string) (solved []string, last int64) {
	i := strings.LastIndexByte(rec, '|')
	last, _ = strconv.ParseInt(rec[i+1:], 10, 64)
	return strings.Split(rec[:i], ","), last
}

// setRecord writes a player's record, appending a line for a new player.
func setRecord(addr address, rec string) {
	a := addr.String()
	k := bucketOf(a)
	bucket := ""
	if v := players.Get(k); v != nil {
		bucket = v.(string)
	}
	line := a + " " + rec
	if start, end := findLine(bucket, a); start >= 0 {
		bucket = bucket[:start] + line + bucket[end:]
	} else if bucket == "" {
		bucket = line
	} else {
		bucket += "\n" + line
	}
	players.Set(k, bucket)
}

// --- public reads: values only, never pointers into hub state ---

// Admin returns the current admin address.
func Admin() address { return admin }

// HasSolved reports whether addr has beaten the level.
func HasSolved(addr address, slug string) bool {
	solved, _ := recordOf(addr)
	for _, s := range solved {
		if s == slug {
			return true
		}
	}
	return false
}

// Solves returns the slugs addr has beaten, in slug order (a fresh slice).
func Solves(addr address) []string {
	solved, _ := recordOf(addr)
	out := make([]string, len(solved))
	copy(out, solved)
	// insertion sort: at most a handful of slugs
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j-1] > out[j]; j-- {
			out[j-1], out[j] = out[j], out[j-1]
		}
	}
	return out
}

// Rank returns addr's competition rank: one more than the number of players
// with more casks, so ties share a rank. 0 if unranked. No index to maintain.
func Rank(addr address) int {
	solved, _ := recordOf(addr)
	if len(solved) == 0 {
		return 0
	}
	rank := 1
	for k := len(solved) + 1; k <= maxSolves; k++ {
		rank += byCount[k]
	}
	return rank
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
func Players() int { return nPlayers }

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
