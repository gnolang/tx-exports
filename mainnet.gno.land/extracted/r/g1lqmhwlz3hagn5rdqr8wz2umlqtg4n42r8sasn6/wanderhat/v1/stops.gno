package wanderhat

import (
	"chain"

	"gno.land/p/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/gnomeart/v0"
	"gno.land/p/nt/avl/v0"
)

type stop struct {
	Key      string
	Name     string
	App      string // the app's realm path, e.g. gno.land/r/.../taproom/v2
	Checker  string // realm allowed to stamp this stop
	Item     string // gnomeart item key
	Category string
	How      string // one line: what counts as a visit
	Active   bool
	Approved bool // false while the proposal waits for a curator
	Claims   int
	Proposer string
}

const (
	maxStops   = 200 // approved stops
	maxPending = 20  // proposals waiting for a curator at once
)

var (
	owner    string
	paused   bool
	curators = avl.NewTree() // addr -> true
	team     = avl.NewTree() // addr -> true (excluded from public counts)
	stops    = avl.NewTree() // key -> *stop
	stopList []string        // keys, in listing order
	nPending int             // proposals not yet approved
)

const checkerBase = "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/"

// seedStops opens the first stops at deploy time. Each checker realm lives
// at stops/<key>/v1 and is deployed after this realm.
func seedStops() {
	seed("usernames", "Gno.land usernames", "gno.land/r/sys/users", "nametag", "identity", "Register a gno.land username")
	seed("taproom", "Taproom", "gno.land/r/g1vxsg6ht4nklaud70yaszcgkhc9ttancr9nlzzq/taproom/v2", "tankard", "games", "Play and settle one Taproom round")
	seed("hearthstitch", "Hearthstitch", "gno.land/r/g1ehtav8lrn8aw8fg2dcwr93ey4ulawvd5akf4mk/hearthstitch", "spool", "art", "Place one stitch on the shared canvas")
}

func seed(key, name, app, item, category, how string) {
	stops.Set(key, &stop{Key: key, Name: name, App: app, Checker: checkerBase + key + "/v1",
		Item: item, Category: category, How: how, Active: true, Approved: true, Proposer: owner})
	stopList = append(stopList, key)
}

func getStop(k string) *stop {
	v := stops.Get(k)
	if v == nil {
		return nil
	}
	return v.(*stop)
}

// Owner returns the admin address.
func Owner() string { return owner }

func assertNotPaused() {
	if paused {
		panic("Wanderhat is paused for maintenance")
	}
}

func assertOwner(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() || prev.Address().String() != owner {
		panic("owner only")
	}
}

func assertCurator(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() || !curators.Has(prev.Address().String()) {
		panic("curator only")
	}
}

// ProposeStop lets anyone suggest a stop. It stays inactive until a curator
// approves it. checker is the realm that will verify visits and call Stamp.
// At most maxPending proposals wait at once; curators reject spam.
func ProposeStop(cur realm, key, name, app, checker, item, category, how string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("propose from your own wallet")
	}
	if !validKey(key) {
		panic("stop key must be 1-24 chars of a-z, 0-9 and -")
	}
	if stops.Has(key) {
		panic("stop key already used")
	}
	if !gnomeart.HasItem(item) {
		panic("unknown item: " + item)
	}
	if nPending >= maxPending {
		panic("too many stops are waiting for a curator; try again later")
	}
	if len(stopList)-nPending >= maxStops {
		panic("stop list is full")
	}
	st := &stop{
		Key:      key,
		Name:     cleanText(name, 40),
		App:      cleanPath(app),
		Checker:  cleanPath(checker),
		Item:     item,
		Category: cleanText(category, 20),
		How:      cleanText(how, 90),
		Proposer: prev.Address().String(),
	}
	if st.Name == "" || st.App == "" || st.Checker == "" {
		panic("name, app and checker are required")
	}
	stops.Set(key, st)
	stopList = append(stopList, key)
	nPending++
	chain.Emit("StopProposed", "stop", key, "checker", st.Checker)
}

// ApproveStop activates a proposed stop (curators only).
func ApproveStop(cur realm, key string) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil {
		panic("no such stop")
	}
	if !st.Approved {
		st.Approved = true
		nPending--
	}
	st.Active = true
	chain.Emit("StopApproved", "stop", key)
	note("New stop open: " + st.Name)
}

// RejectStop deletes a proposal that was never approved (curators only), so
// spam cannot fill the waiting list for good.
func RejectStop(cur realm, key string) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil || st.Approved {
		panic("only a waiting proposal can be rejected")
	}
	stops.Remove(key)
	for i, k := range stopList {
		if k == key {
			stopList = append(stopList[:i], stopList[i+1:]...)
			break
		}
	}
	nPending--
	chain.Emit("StopRejected", "stop", key)
}

// SetStopActive turns an approved stop on or off (curators only), e.g. when
// its app moves to a new version.
func SetStopActive(cur realm, key string, active bool) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil || !st.Approved {
		panic("no such approved stop")
	}
	st.Active = active
}

// SetChecker points a stop at a new checker realm (curators only).
func SetChecker(cur realm, key, checker string) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil {
		panic("no such stop")
	}
	p := cleanPath(checker)
	if p == "" {
		panic("bad checker path")
	}
	st.Checker = p
}

// AddCurator / RemoveCurator (owner only).
func AddCurator(cur realm, addr string) {
	assertOwner(cur)
	if !address(addr).IsValid() {
		panic("bad address")
	}
	curators.Set(addr, true)
}

func RemoveCurator(cur realm, addr string) {
	assertOwner(cur)
	curators.Remove(addr)
}

// SetPaused stops all writes (owner only).
func SetPaused(cur realm, p bool) {
	assertOwner(cur)
	paused = p
}

// MarkTeamWallet excludes a wallet from the public "real users" counts.
func MarkTeamWallet(cur realm, addr string, isTeam bool) {
	assertOwner(cur)
	if !address(addr).IsValid() {
		panic("bad address")
	}
	if isTeam {
		team.Set(addr, true)
	} else {
		team.Remove(addr)
	}
}

func cleanPath(p string) string {
	if len(p) > 200 || len(p) < 10 {
		return ""
	}
	if p[:9] != "gno.land/" {
		return ""
	}
	for _, r := range p {
		if !((r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '/' || r == '_' || r == '.' || r == '-') {
			return ""
		}
	}
	return p
}
