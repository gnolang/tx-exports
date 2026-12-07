// Package realmrank is RealmRank: an on-chain curation registry for
// gno.land realms — the "front page" other builders check before reusing
// a realm.
//
// Anyone can register a realm (path + name + one-line purpose). Anyone can
// endorse a registered realm by staking a small ugnot deposit sent with
// the call; the deposit is returned in full when the endorsement is
// withdrawn. Rankings are computed from endorsements, stake-weighted,
// with a decay that halves the weight of an endorsement every
// HalfLifeBlocks so fresh stake counts more and new realms can rise.
//
// The ranked list is readable two ways: by humans through Render
// (gnoweb, no wallet needed), and by other realms through the exported
// query functions (TopPaths, GetScore, ...) via cross-realm call.
package realmrank

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// MinEndorsement is the smallest endorsement deposit, in ugnot
// (0.1 GNOT). It exists only as anti-spam weight; it is never a
// payment — Withdraw returns it in full.
const MinEndorsement = 100_000

// HalfLifeBlocks is the endorsement decay period. An endorsement's
// weight halves every HalfLifeBlocks blocks (~3.5 days at Onyx's ~6s
// blocks), so rankings reflect current conviction, not ancient stake.
const HalfLifeBlocks = 50_000

// MaxRealms caps the registry so Render and ranking stay cheap.
const MaxRealms = 500

type RealmEntry struct {
	Path             string
	Name             string
	Purpose          string
	Registrant       address
	RegisteredHeight int64
}

type Endorsement struct {
	RealmPath string
	Endorser  address
	Amount    int64 // ugnot currently staked
	Height    int64 // height of the latest (top-up) endorsement
}

var (
	realms       []*RealmEntry
	realmIndex   = map[string]int{} // path -> index into realms
	endorsements []*Endorsement
	endorsementK = map[string]*Endorsement{} // path|endorser -> endorsement
)

func ekey(path string, endorser address) string {
	return path + "|" + endorser.String()
}

// Register adds a realm to the registry. The realm path must be a
// gno.land/r/... path that is not already registered. Name and purpose
// are rendered in markdown tables, so markdown-breaking characters are
// rejected at write time.
func Register(cur realm, path string, name string, purpose string) {
	if !strings.HasPrefix(path, "gno.land/r/") {
		panic("realmrank: path must start with gno.land/r/")
	}
	if len(path) > 120 || len(name) == 0 || len(name) > 60 ||
		len(purpose) == 0 || len(purpose) > 140 {
		panic("realmrank: bad name/purpose length")
	}
	if strings.ContainsAny(name, "|[]`#\n\r") ||
		strings.ContainsAny(purpose, "|\n\r") {
		panic("realmrank: name/purpose contain markdown-breaking characters")
	}
	if _, exists := realmIndex[path]; exists {
		panic("realmrank: realm already registered")
	}
	if len(realms) >= MaxRealms {
		panic("realmrank: registry full")
	}
	e := &RealmEntry{
		Path:             path,
		Name:             name,
		Purpose:          purpose,
		Registrant:       cur.Previous().Address(),
		RegisteredHeight: runtime.ChainHeight(),
	}
	realmIndex[path] = len(realms)
	realms = append(realms, e)
}

// Endorse stakes the ugnot sent with this call on a registered realm.
// Only direct user calls are accepted: the origin-send envelope is only
// meaningful when this realm is its direct recipient. Calling Endorse
// again on the same realm tops the deposit up and refreshes the
// endorsement's height (resetting its decay).
func Endorse(cur realm, path string) {
	if !cur.Previous().IsUserCall() {
		panic("realmrank: endorsements only via direct user call")
	}
	if _, exists := realmIndex[path]; !exists {
		panic("realmrank: realm not registered")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount < MinEndorsement {
		panic("realmrank: endorsement below minimum (100000ugnot)")
	}
	caller := cur.Previous().Address()
	k := ekey(path, caller)
	if e, exists := endorsementK[k]; exists {
		e.Amount += amount
		e.Height = runtime.ChainHeight()
		return
	}
	e := &Endorsement{
		RealmPath: path,
		Endorser:  caller,
		Amount:    amount,
		Height:    runtime.ChainHeight(),
	}
	endorsementK[k] = e
	endorsements = append(endorsements, e)
}

// Withdraw returns the caller's full endorsement deposit for a realm
// and removes the endorsement. State is updated before coins move.
func Withdraw(cur realm, path string) {
	if !cur.Previous().IsUserCall() {
		panic("realmrank: withdrawals only via direct user call")
	}
	caller := cur.Previous().Address()
	k := ekey(path, caller)
	e, exists := endorsementK[k]
	if !exists {
		panic("realmrank: no endorsement to withdraw")
	}
	amount := e.Amount
	delete(endorsementK, k)
	for i, x := range endorsements {
		if x == e {
			endorsements = append(endorsements[:i], endorsements[i+1:]...)
			break
		}
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		caller,
		chain.NewCoins(chain.NewCoin("ugnot", amount)),
	)
}

// decayedWeight halves an endorsement's weight once per HalfLifeBlocks
// of age. Pure function — unit-tested directly.
func decayedWeight(amount int64, ageBlocks int64) int64 {
	if ageBlocks <= 0 {
		return amount
	}
	halvings := ageBlocks / HalfLifeBlocks
	if halvings >= 62 {
		return 0
	}
	return amount >> uint(halvings)
}

// GetScore returns the current decayed ranking score of a realm
// (0 for an unregistered path).
func GetScore(path string) int64 {
	now := runtime.ChainHeight()
	var score int64
	for _, e := range endorsements {
		if e.RealmPath == path {
			score += decayedWeight(e.Amount, now-e.Height)
		}
	}
	return score
}

// GetRawStake returns the total ugnot currently staked on a realm,
// without decay.
func GetRawStake(path string) int64 {
	var total int64
	for _, e := range endorsements {
		if e.RealmPath == path {
			total += e.Amount
		}
	}
	return total
}

// GetEndorserCount returns how many distinct addresses currently
// endorse a realm.
func GetEndorserCount(path string) int {
	n := 0
	for _, e := range endorsements {
		if e.RealmPath == path {
			n++
		}
	}
	return n
}

// Count returns how many realms are registered.
func Count() int {
	return len(realms)
}

// TopPaths returns up to n realm paths ordered by current score
// (ties: raw stake, then path). This is the cross-realm readable
// ranking: any other realm can import this package and call it.
func TopPaths(n int) []string {
	idx := make([]int, len(realms))
	for i := range idx {
		idx[i] = i
	}
	// insertion sort; registries are small (<= MaxRealms)
	for i := 1; i < len(idx); i++ {
		for j := i; j > 0 && ranksBefore(idx[j], idx[j-1]); j-- {
			idx[j], idx[j-1] = idx[j-1], idx[j]
		}
	}
	if n > len(idx) {
		n = len(idx)
	}
	out := make([]string, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, realms[idx[i]].Path)
	}
	return out
}

func ranksBefore(a, b int) bool {
	ra, rb := realms[a], realms[b]
	sa, sb := GetScore(ra.Path), GetScore(rb.Path)
	if sa != sb {
		return sa > sb
	}
	ta, tb := GetRawStake(ra.Path), GetRawStake(rb.Path)
	if ta != tb {
		return ta > tb
	}
	return ra.Path < rb.Path
}

// Render draws the board for gnoweb. Render("") shows the ranked
// registry; Render("realm/gno.land/r/...") shows one realm in detail.
func Render(path string) string {
	if strings.HasPrefix(path, "realm/") {
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	}
	var b strings.Builder
	b.WriteString("# RealmRank — the front page of gno.land\n\n")
	b.WriteString("Every realm, ranked by the builders who stake on them. " +
		"Endorsements are ugnot deposits, returned in full on withdraw; " +
		"their weight halves every " + strconv.Itoa(HalfLifeBlocks) +
		" blocks so fresh stake counts more.\n\n")
	b.WriteString(strconv.Itoa(len(realms)) + " realms registered.\n\n")
	b.WriteString("| # | Realm | Score (decayed) | Staked (ugnot) | Endorsers |\n")
	b.WriteString("|---|-------|-----------------|----------------|-----------|\n")
	tops := TopPaths(len(realms))
	for i, p := range tops {
		e := realms[realmIndex[p]]
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | [" + e.Name + "](/r/" + strings.TrimPrefix(p, "gno.land/r/") + ")" +
			" | " + strconv.FormatInt(GetScore(p), 10) +
			" | " + strconv.FormatInt(GetRawStake(p), 10) +
			" | " + strconv.Itoa(GetEndorserCount(p)) + " |\n")
	}
	return b.String()
}

func renderRealm(p string) string {
	i, exists := realmIndex[p]
	if !exists {
		return "# RealmRank\n\nRealm not registered: " + p + "\n"
	}
	e := realms[i]
	var b strings.Builder
	b.WriteString("# " + e.Name + "\n\n")
	b.WriteString("- Path: `" + e.Path + "`\n")
	b.WriteString("- Purpose: " + e.Purpose + "\n")
	b.WriteString("- Registrant: " + e.Registrant.String() + "\n")
	b.WriteString("- Registered at height: " + strconv.FormatInt(e.RegisteredHeight, 10) + "\n")
	b.WriteString("- Score (decayed): " + strconv.FormatInt(GetScore(p), 10) + "\n")
	b.WriteString("- Staked (ugnot): " + strconv.FormatInt(GetRawStake(p), 10) + "\n")
	b.WriteString("- Endorsers: " + strconv.Itoa(GetEndorserCount(p)) + "\n")
	return b.String()
}
