// Package realmrankreader is RealmRank Reader: a small companion
// realm whose only job is to *consume* RealmRank's ranking from
// another realm and render it.
//
// RealmRank's whole reason to live on-chain is that its ranking is
// state other realms can read and react to. Until this realm existed,
// that was an API claim demonstrated with a CLI query. This realm is
// the claim made concrete: it holds no registry of its own, imports
// RealmRank, and every number on its page was obtained by cross-realm
// call at render time. A launchpad, wallet or DAO on gno.land would
// consume the ranking exactly the way this realm does.
package realmrankreader

import (
	"chain/runtime"
	"strconv"
	"strings"

	rr "gno.land/r/g1dmmk0252asyuzhzwyse6yw7zt5m5p7uzejy5t6/realmrank"
)

// SourcePath names the RealmRank realm this reader consumes. The
// deploy staging rewrites it (together with the import above) to the
// deployed address-namespaced path.
const SourcePath = "gno.land/r/g1dmmk0252asyuzhzwyse6yw7zt5m5p7uzejy5t6/realmrank"

// TopRealms returns the current top-n realm paths from RealmRank,
// read cross-realm at call time.
func TopRealms(n int) []string {
	return rr.TopPaths(n)
}

// Featured returns the path of the current #1 realm, or "" when the
// registry is empty.
func Featured() string {
	tops := rr.TopPaths(1)
	if len(tops) == 0 {
		return ""
	}
	return tops[0]
}

// FeaturedScore returns the current decayed score of the #1 realm
// (0 when the registry is empty).
func FeaturedScore() int64 {
	p := Featured()
	if p == "" {
		return 0
	}
	return rr.GetScore(p)
}

// RegistrySize returns how many realms RealmRank currently holds,
// read cross-realm.
func RegistrySize() int {
	return rr.Count()
}

// Render draws this reader's page: RealmRank's live top-5, obtained
// by cross-realm call from this realm — the ranking as composable
// state, not as a web page.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# RealmRank Reader — the ranking, consumed cross-realm\n\n")
	b.WriteString("This realm holds no registry of its own. Everything below was read " +
		"from `" + SourcePath + "` by cross-realm call at height " +
		strconv.FormatInt(runtime.ChainHeight(), 10) +
		" — the same numbers any realm, launchpad or DAO on gno.land can build on.\n\n")
	count := rr.Count()
	if count == 0 {
		b.WriteString("RealmRank currently has no registered realms.\n")
		return b.String()
	}
	b.WriteString("RealmRank registry size: " + strconv.Itoa(count) +
		" realms. Top of the board, as read by this realm:\n\n")
	b.WriteString("| # | Realm | Score (decayed) | Staked (ugnot) | Endorsers |\n")
	b.WriteString("|---|-------|-----------------|----------------|-----------|\n")
	tops := rr.TopPaths(5)
	for i, p := range tops {
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | `" + p + "`" +
			" | " + strconv.FormatInt(rr.GetScore(p), 10) +
			" | " + strconv.FormatInt(rr.GetRawStake(p), 10) +
			" | " + strconv.Itoa(rr.GetEndorserCount(p)) + " |\n")
	}
	b.WriteString("\nFeatured realm: `" + tops[0] + "` — score " +
		strconv.FormatInt(rr.GetScore(tops[0]), 10) +
		", read live by this realm.\n")
	return b.String()
}
