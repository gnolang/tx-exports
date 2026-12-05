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
	Claims   int
	Proposer string
}

var (
	owner    string
	paused   bool
	curators = avl.NewTree() // addr -> true
	team     = avl.NewTree() // addr -> true (excluded from public counts)
	stops    = avl.NewTree() // key -> *stop
	stopList []string        // keys, in listing order
)

const checkerBase = "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/"

// seedStops opens the first stops at deploy time. Each checker realm lives
// at stops/<key>/v0 and is deployed after this realm.
func seedStops() {
	seed("usernames", "Gno.land usernames", "gno.land/r/sys/users", "nametag", "identity", "Register a gno.land username")
	seed("taproom", "Taproom", "gno.land/r/g1vxsg6ht4nklaud70yaszcgkhc9ttancr9nlzzq/taproom/v2", "tankard", "games", "Play and settle one Taproom round")
	seed("hearthstitch", "Hearthstitch", "gno.land/r/g1ehtav8lrn8aw8fg2dcwr93ey4ulawvd5akf4mk/hearthstitch", "spool", "art", "Place one stitch on the shared canvas")
}

func seed(key, name, app, item, category, how string) {
	stops.Set(key, &stop{Key: key, Name: name, App: app, Checker: checkerBase + key + "/v0",
		Item: item, Category: category, How: how, Active: true, Proposer: owner})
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
	if len(stopList) >= 200 {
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
	chain.Emit("StopProposed", "stop", key, "checker", st.Checker)
}

// ApproveStop activates a proposed stop (curators only).
func ApproveStop(cur realm, key string) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil {
		panic("no such stop")
	}
	st.Active = true
	chain.Emit("StopApproved", "stop", key)
	note("New stop open: " + st.Name)
}

// SetStopActive turns a stop on or off (curators only), e.g. when its app
// moves to a new version.
func SetStopActive(cur realm, key string, active bool) {
	assertCurator(cur)
	st := getStop(key)
	if st == nil {
		panic("no such stop")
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
	st.Checker = cleanPath(checker)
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
