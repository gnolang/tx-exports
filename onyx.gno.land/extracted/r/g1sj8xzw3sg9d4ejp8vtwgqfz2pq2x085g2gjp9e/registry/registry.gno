// Package registry is Antibody's shared immune memory (SRS 6): protected
// realm enrolments, antibodies (attacker fingerprints), trip history and
// autopsies, with JSON read APIs for Mission Control and an on-chain
// Render() dashboard.
//
// Shields subscribe with:
//
//	shield.Subscribe("antibody", registry.IsBlocked, 1)
//
// Roles: one admin (transferable, e.g. to a DAO), reporters (watcher and
// Medic keys) that publish antibodies, trips and autopsies, and realm
// owners, who are the addresses that own a realm's namespace.
package registry

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	selfPath = "gno.land/r/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/registry"

	PageSize       = 50   // FR-R-35
	MaxAutopsySize = 8192 // FR-R-21
	idWidth        = 10   // zero-padded keys iterate in creation order
)

// Realm statuses.
const (
	StatusActive  = "active"
	StatusPaused  = "paused"
	StatusRetired = "retired"
	StatusExpired = "expired" // computed for antibodies past expiresAt
)

// ProtectedRealm is an enrolled realm (FR-R-01).
type ProtectedRealm struct {
	Path         string
	Name         string
	Owner        address
	EnrolledAt   int64
	Status       string
	Lab          bool
	LastTripID   string
	BlockedCalls int
	Reporters    []address // FR-R-04: empty = every registry reporter
}

// Antibody is a published attacker fingerprint (FR-R-10..18).
type Antibody struct {
	ID           string
	CallerAddr   address
	CallerPath   string
	SourceHash   string
	Victim       string
	RuleID       string
	Severity     int
	Status       string // active | retired (expiry is computed)
	Sandbox      bool
	ExpiresAt    int64 // 0 = never
	Reporter     address
	TxHash       string
	CreatedAt    int64
	AutopsyID    string
	RetireReason string
	ParentID     string // FR-R-16: set on a source-hash variant
}

// Trip is one breaker trip logged by a reporter (FR-R-20).
type Trip struct {
	ID       string
	Victim   string
	RuleID   string
	TxHash   string
	Height   int64
	Reporter address
	LoggedAt time.Time
}

// Addendum is a dated correction appended to an autopsy (FR-R-23).
type Addendum struct {
	Height   int64
	Markdown string
}

// Autopsy is the Medic's report on an antibody (FR-R-21..23).
type Autopsy struct {
	ID            string
	AntibodyID    string
	Markdown      string
	Model         string
	PromptVersion string
	CreatedAt     int64
	Addenda       []Addendum
}

// Reporter is a key allowed to write antibodies, trips and autopsies.
type Reporter struct {
	Addr      address
	AddedAt   int64
	Published int
	Retired   int // antibodies of this reporter later retired (FR-R-17)
}

var (
	admin = address("g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e")

	realms     = avl.NewTree() // path -> *ProtectedRealm
	antibodies = avl.NewTree() // padded id -> *Antibody
	byAddr     = avl.NewTree() // caller address -> []string ids
	byPath     = avl.NewTree() // caller realm path -> []string ids
	byHash     = avl.NewTree() // source hash -> []string ids (FR-R-16)
	trips      = avl.NewTree() // padded id -> *Trip
	tripByTx   = avl.NewTree() // tx hash -> trip id
	autopsies  = avl.NewTree() // padded id -> *Autopsy
	reporters  = avl.NewTree() // address -> *Reporter

	nextAntibody, nextTrip, nextAutopsy = 1, 1, 1
	blockedTotal                        int

	labMaxExpiry      int64 = 200 // FR-R-18
	missionControlURL       = ""
)

func init() {
	// The watcher key is the first reporter; deploy.sh substitutes it.
	addReporter(address("g15mhgzjaaru5tl8eqquvyn2984nmrjekzaxxw9r"))
}

// ---- roles ----------------------------------------------------------------

// Helpers take the caller's address: in a realm, a function whose first
// parameter is a realm is a crossing function.

func mustAdmin(c address) {
	if c != admin {
		panic("registry: unauthorized: admin only")
	}
}

// mustReporterFor is mustReporter plus the victim realm's own allowlist
// (FR-R-04): when the owner has chosen reporters, only those may write about
// that realm.
func mustReporterFor(c address, r *ProtectedRealm) *Reporter {
	rep := mustReporter(c)
	if len(r.Reporters) == 0 {
		return rep
	}
	for _, a := range r.Reporters {
		if a == c {
			return rep
		}
	}
	panic("registry: unauthorized: reporter not trusted by " + r.Path)
}

func mustReporter(c address) *Reporter {
	v := reporters.Get(c.String())
	if v == nil {
		panic("registry: unauthorized: reporter only")
	}
	return v.(*Reporter)
}

// Admin returns the admin address.
func Admin() address { return admin }

// TransferAdmin hands the admin role to another address, such as a DAO
// realm's address (FR-R-03).
func TransferAdmin(cur realm, to address) {
	mustAdmin(cur.Previous().Address())
	if !to.IsValid() {
		panic("registry: invalid address")
	}
	admin = to
}

// AddReporter adds a watcher or Medic key (FR-R-02). Admin only.
func AddReporter(cur realm, addr address) {
	mustAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic("registry: invalid address")
	}
	addReporter(addr)
}

func addReporter(addr address) {
	if !reporters.Has(addr.String()) {
		reporters.Set(addr.String(), &Reporter{Addr: addr, AddedAt: runtime.ChainHeight()})
	}
}

// RemoveReporter revokes a reporter key (FR-R-02, TH-02). Admin only.
func RemoveReporter(cur realm, addr address) {
	mustAdmin(cur.Previous().Address())
	reporters.Remove(addr.String())
}

// IsReporter reports whether addr may publish.
func IsReporter(addr address) bool { return reporters.Has(addr.String()) }

// SetLabMaxExpiry sets the longest sandbox antibody lifetime in blocks.
func SetLabMaxExpiry(cur realm, blocks int64) {
	mustAdmin(cur.Previous().Address())
	if blocks < 1 {
		panic("registry: labMaxExpiry must be positive")
	}
	labMaxExpiry = blocks
}

// SetMissionControlURL sets the web app link shown on the dashboard.
func SetMissionControlURL(cur realm, url string) {
	mustAdmin(cur.Previous().Address())
	if url != "" && !strings.HasPrefix(url, "https://") && !strings.HasPrefix(url, "http://") {
		panic("registry: url must be http(s)")
	}
	missionControlURL = url
}

// ---- enrolment --------------------------------------------------------------

// namespaceOf returns the owner address of "gno.land/r/<g1addr>/<name>".
func namespaceOf(realmPath string) (address, bool) {
	rest, ok := strings.CutPrefix(realmPath, "gno.land/r/")
	if !ok {
		return "", false
	}
	i := strings.Index(rest, "/")
	if i <= 0 || i == len(rest)-1 {
		return "", false
	}
	a := address(rest[:i])
	return a, a.IsValid()
}

// Enroll registers a protected realm (FR-R-01). On Onyx only an address can
// deploy under its own namespace, so the namespace address is the realm's
// owner. Callers allowed: that owner, the realm itself (self-enrolment from
// its init), or the admin.
func Enroll(cur realm, realmPath, displayName string) {
	owner, ok := namespaceOf(realmPath)
	if !ok {
		panic("registry: realm path must be gno.land/r/<address>/<name>")
	}
	prev := cur.Previous()
	if prev.Address() != owner && prev.PkgPath() != realmPath && prev.Address() != admin {
		panic("registry: unauthorized: only the namespace owner, the realm itself or the admin may enrol")
	}
	if realms.Has(realmPath) {
		panic("registry: already enrolled")
	}
	if displayName == "" || len(displayName) > 64 {
		panic("registry: name must be 1..64 characters")
	}
	realms.Set(realmPath, &ProtectedRealm{
		Path: realmPath, Name: displayName, Owner: owner,
		EnrolledAt: runtime.ChainHeight(), Status: StatusActive,
	})
}

// SetLab flags a realm as an Attack Lab realm (FR-R-01, FR-R-18). Admin only.
func SetLab(cur realm, realmPath string, isLab bool) {
	mustAdmin(cur.Previous().Address())
	mustRealm(realmPath).Lab = isLab
}

// MarkActive records that a realm was unpaused (after an owner unpause or a
// lab reset). Reporter, realm owner or admin.
func MarkActive(cur realm, realmPath string) {
	r := mustRealm(realmPath)
	c := cur.Previous().Address()
	if c != r.Owner && c != admin {
		if !reporters.Has(c.String()) {
			panic("registry: unauthorized")
		}
		mustReporterFor(c, r)
	}
	r.Status = StatusActive
}

// CountBlocked adds n rejected BLOCKED/PAUSED calls seen by the watcher
// (FR-W-10) to a realm's counter. Reporter only.
func CountBlocked(cur realm, realmPath string, n int) {
	r := mustRealm(realmPath)
	mustReporterFor(cur.Previous().Address(), r)
	if n < 1 || n > 10000 {
		panic("registry: n must be 1..10000")
	}
	r.BlockedCalls += n
	blockedTotal += n
}

// TrustReporter adds a registry reporter to a realm's own allowlist
// (FR-R-04). Once the list is non-empty, only listed reporters may publish,
// log trips or attach autopsies about that realm. Realm owner or admin.
func TrustReporter(cur realm, realmPath string, addr address) {
	r := mustOwnerOrAdmin(cur.Previous().Address(), realmPath)
	if !reporters.Has(addr.String()) {
		panic("registry: not a registry reporter")
	}
	for _, a := range r.Reporters {
		if a == addr {
			return
		}
	}
	if len(r.Reporters) >= 10 {
		panic("registry: at most 10 trusted reporters per realm")
	}
	r.Reporters = append(r.Reporters, addr)
}

// UntrustReporter removes a reporter from a realm's allowlist; an empty list
// trusts every registry reporter again. Realm owner or admin.
func UntrustReporter(cur realm, realmPath string, addr address) {
	r := mustOwnerOrAdmin(cur.Previous().Address(), realmPath)
	out := r.Reporters[:0]
	for _, a := range r.Reporters {
		if a != addr {
			out = append(out, a)
		}
	}
	r.Reporters = out
}

func mustOwnerOrAdmin(c address, realmPath string) *ProtectedRealm {
	r := mustRealm(realmPath)
	if c != r.Owner && c != admin {
		panic("registry: unauthorized: realm owner or admin only")
	}
	return r
}

func mustRealm(path string) *ProtectedRealm {
	v := realms.Get(path)
	if v == nil {
		panic("registry: realm not enrolled: " + path)
	}
	return v.(*ProtectedRealm)
}

func padID(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", idWidth-len(s)) + s
}

func pad(id string) string {
	n, err := strconv.Atoi(id)
	if err != nil || n < 1 {
		return ""
	}
	return padID(n)
}
