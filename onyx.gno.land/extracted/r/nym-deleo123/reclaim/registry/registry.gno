// Package registry is the Reclaim registry: realms register their Deposit Terms
// and a reclaim handler, and users reclaim their deposits from many realms in one
// transaction.
//
// Bytes are always freed inside the user's own transaction, so the chain refunds
// the user. The registry never holds or moves coins.
package registry

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/terms"
)

// ReclaimFn releases up to max of user's records in the registering realm and
// returns how many records and estimated bytes were released. It is a closure
// created by the registering realm, so it runs with that realm's authority.
type ReclaimFn func(user address, max int) (records int, estBytes int64)

// QueryFn reports how many records and estimated bytes user can reclaim.
type QueryFn func(user address) (records int, estBytes int64)

// Events.
const (
	EventRegistered   = "ReclaimRealmRegistered"
	EventTermsUpdated = "ReclaimRealmTermsUpdated"
	EventReclaimed    = "Reclaimed"
)

// Limits.
const (
	MaxPerRealm    = 100 // records per realm per call
	MaxRealms      = 20  // realms per ReclaimMany call
	MaxListed      = 200 // realms returned by list queries
	MaxNameLen     = 64
	MaxDescription = 500
)

// Entry is one registered realm.
type Entry struct {
	Path             string
	Name             string
	Description      string
	Terms            []terms.Terms // history, oldest first
	RegisteredHeight int64
	UpdatedHeight    int64
	Reclaims         int   // successful reclaim calls through the registry
	ReclaimedRecords int   // records released through the registry
	ReclaimedBytes   int64 // estimated bytes released through the registry
	reclaim          ReclaimFn
	query            QueryFn
}

// CurrentTerms returns the latest terms.
func (e *Entry) CurrentTerms() terms.Terms { return e.Terms[len(e.Terms)-1] }

var (
	entries        = avl.NewTree() // path -> *Entry
	totalReclaims  int
	totalRecords   int
	totalBytes     int64
	// No per-user state here: anything stored per user would lock a deposit
	// from them on every reclaim. Unique-user counts come from the indexer.
)

// Register registers (or re-registers) the calling realm. It must be called by a
// realm, never by a user: the realm is identified by its own package path.
//
//	registry.Register(cross(cur), "My Realm", "what it does", myTerms, reclaimFn, queryFn)
func Register(cur realm, name, description string, t terms.Terms, reclaim ReclaimFn, query QueryFn) {
	caller := cur.Previous()
	if caller.IsUser() {
		panic("registry: only a realm can register itself")
	}
	path := caller.PkgPath()
	if !strings.Contains(path, "/r/") {
		panic("registry: only /r/ realms can register")
	}
	if reclaim == nil || query == nil {
		panic("registry: reclaim and query handlers are required")
	}
	if err := t.Validate(); err != nil {
		panic("registry: " + err.Error())
	}
	name = clip(strings.TrimSpace(name), MaxNameLen)
	if name == "" {
		name = path
	}
	description = clip(strings.TrimSpace(description), MaxDescription)
	h := runtimeHeight()

	if v := entries.Get(path); v != nil {
		e := v.(*Entry)
		e.Name, e.Description = name, description
		e.reclaim, e.query = reclaim, query
		e.UpdatedHeight = h
		if t.Version != e.CurrentTerms().Version {
			if t.Version < e.CurrentTerms().Version {
				panic("registry: terms version cannot go backwards")
			}
			e.Terms = append(e.Terms, t)
			chain.Emit(EventTermsUpdated, "realm", path, "version", strconv.Itoa(t.Version), "terms", t.Encode())
		}
		return
	}
	entries.Set(path, &Entry{
		Path:             path,
		Name:             name,
		Description:      description,
		Terms:            []terms.Terms{t},
		RegisteredHeight: h,
		UpdatedHeight:    h,
		reclaim:          reclaim,
		query:            query,
	})
	chain.Emit(EventRegistered, "realm", path, "name", name, "terms", t.Encode())
}

// Unregister removes the calling realm from the registry. Only the realm itself
// can do this; users keep their records in the realm and can still release them there.
func Unregister(cur realm) {
	path := cur.Previous().PkgPath()
	if _, ok := entries.Remove(path); !ok {
		panic("registry: realm not registered: " + path)
	}
	chain.Emit("ReclaimRealmUnregistered", "realm", path)
}

// ReclaimFrom releases up to max of the signer's records in one registered realm.
// The bytes are freed in the signer's own transaction, so the chain refunds the signer.
func ReclaimFrom(cur realm, realmPath string, max int) (int, int64) {
	user := mustUser(cur)
	return reclaimOne(user, realmPath, max)
}

// ReclaimMany reclaims from several realms in one call. paths is a comma-separated
// list (at most MaxRealms). Realms the user has nothing in are skipped.
// This is the fallback for wallets/networks without MsgRun.
func ReclaimMany(cur realm, paths string, maxPerRealm int) (int, int64) {
	user := mustUser(cur)
	list := strings.Split(paths, ",")
	if len(list) > MaxRealms {
		panic("registry: too many realms in one call")
	}
	var n int
	var b int64
	for _, p := range list {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		e := mustEntry(p)
		if c, _ := e.query(user); c == 0 {
			continue
		}
		rn, rb := reclaimOne(user, p, maxPerRealm)
		n += rn
		b += rb
	}
	return n, b
}

func reclaimOne(user address, realmPath string, max int) (int, int64) {
	if max < 1 || max > MaxPerRealm {
		panic("registry: max must be between 1 and " + strconv.Itoa(MaxPerRealm))
	}
	e := mustEntry(realmPath)
	n, b := e.reclaim(user, max)
	if n > 0 {
		e.Reclaims++
		e.ReclaimedRecords += n
		e.ReclaimedBytes += b
		totalReclaims++
		totalRecords += n
		totalBytes += b
	}
	chain.Emit(EventReclaimed,
		"user", user.String(),
		"realm", realmPath,
		"records", strconv.Itoa(n),
		"est_bytes", strconv.FormatInt(b, 10),
	)
	return n, b
}

// ---------------------------------------------------------------- read-only queries (vm/qeval)

// IsRegistered reports whether a realm is registered.
func IsRegistered(realmPath string) bool { return entries.Has(realmPath) }

// Count returns the number of registered realms.
func Count() int { return entries.Size() }

// Stats returns registry-wide totals.
func Stats() (realms, reclaims, records int, estBytes int64) {
	return entries.Size(), totalReclaims, totalRecords, totalBytes
}

// Reclaimable returns how much user can reclaim in one realm.
func Reclaimable(user address, realmPath string) (int, int64) {
	return mustEntry(realmPath).query(user)
}

// ReclaimableJSON lists every registered realm where user has reclaimable records:
// [{"realm":"...","records":N,"est_bytes":B}, ...]
func ReclaimableJSON(user address) string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	i := 0
	entries.Iterate("", "", func(path string, v any) bool {
		i++
		e := v.(*Entry)
		n, bytes := e.query(user)
		if n > 0 {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(`{"realm":` + strconv.Quote(path) +
				`,"records":` + strconv.Itoa(n) +
				`,"est_bytes":` + strconv.FormatInt(bytes, 10) + `}`)
		}
		return i >= MaxListed
	})
	b.WriteString("]")
	return b.String()
}

// RealmsJSON lists registered realms with their current terms.
func RealmsJSON(offset, limit int) string {
	if limit < 1 || limit > MaxListed {
		limit = MaxListed
	}
	var b strings.Builder
	b.WriteString("[")
	first := true
	entries.IterateByOffset(offset, limit, func(path string, v any) bool {
		e := v.(*Entry)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"realm":` + strconv.Quote(path) +
			`,"name":` + strconv.Quote(e.Name) +
			`,"description":` + strconv.Quote(e.Description) +
			`,"terms":` + e.CurrentTerms().Encode() +
			`,"terms_versions":` + strconv.Itoa(len(e.Terms)) +
			`,"registered_height":` + strconv.FormatInt(e.RegisteredHeight, 10) +
			`,"reclaims":` + strconv.Itoa(e.Reclaims) +
			`,"reclaimed_bytes":` + strconv.FormatInt(e.ReclaimedBytes, 10) + `}`)
		return false
	})
	b.WriteString("]")
	return b.String()
}

// TermsJSON returns a realm's current terms.
func TermsJSON(realmPath string) string { return mustEntry(realmPath).CurrentTerms().Encode() }

// ---------------------------------------------------------------- helpers

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("registry: reclaiming must be signed by the user (MsgCall or MsgRun)")
	}
	return prev.Address()
}

func mustEntry(path string) *Entry {
	v := entries.Get(path)
	ok := v != nil
	if !ok {
		panic("registry: realm not registered: " + path)
	}
	return v.(*Entry)
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
