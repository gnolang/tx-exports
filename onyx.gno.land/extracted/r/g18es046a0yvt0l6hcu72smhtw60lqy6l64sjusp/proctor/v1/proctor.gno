// Package proctor is the hub realm (PRD §8.1): an app registry, labels for session keys,
// community reports of bad realms with curator verdicts, and self-reported checkups. It
// renders all of it in gnoweb, and the Proctor web app reads it with vm/qeval.
//
// Every write function refuses session keys (guard.MasterOnly), except LabelSession: a
// session must not register, report or curate on its owner's behalf.
package proctor

import (
	"chain"
	"strings"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/guard/v1"
	"gno.land/p/nt/avl/v0"
)

// App is a registered application.
type App struct {
	Slug        string
	Name        string
	URL         string
	Description string
	Owner       address
	Realms      []string // realm paths the app calls
	Scope       []string // recommended allow-path entries
	Verified    bool     // the owner controls the namespace of every realm listed
	CreatedAt   int64
	UpdatedAt   int64
}

// Label names a session key for its master.
type Label struct {
	AppSlug string
	Note    string
	By      address // the master, or the session key itself when it labelled itself
	At      int64
}

// LabelView is a label with the session key it belongs to.
type LabelView struct {
	SessionKey address
	Label      Label
}

// ReportEntry is one user's report about a realm.
type ReportEntry struct {
	By     address
	Reason string
	At     int64
}

// Flag is everything known about one reported or judged realm.
type Flag struct {
	Path        string
	Status      string        // StatusReported, StatusFlagged or StatusCleared
	Reasons     []ReportEntry // the latest MaxReasons reports
	Count       int           // every report ever filed
	VerdictBy   address
	VerdictAt   int64
	VerdictNote string
}

// Checkup is an account's self-reported checkup score (PRD §9.6).
type Checkup struct {
	Score     int
	Sessions  int
	HighRisk  int
	Approvals int
	At        int64
}

// Counters are the totals shown on the home page.
type Counters struct {
	Apps     int
	Labels   int
	Reports  int
	Flagged  int
	Checkups int
}

const (
	StatusReported = "reported"
	StatusFlagged  = "flagged"
	StatusCleared  = "cleared"
)

var (
	// apps: slug -> *App
	apps = avl.NewTree()
	// appsByOwner: owner|slug -> true
	appsByOwner = avl.NewTree()
	// labels: master|sessionKey -> *Label
	labels = avl.NewTree()
	// flags: realm path -> *Flag
	flags = avl.NewTree()
	// reportLog: reporter|realm path -> unix time of their last report
	reportLog = avl.NewTree()
	// checkups: address -> *Checkup
	checkups = avl.NewTree()
	// curators: address -> true
	curators = avl.NewTree()

	admin        address
	pendingAdmin address
	self         string
	counters     Counters
)

func init(cur realm) {
	self = cur.PkgPath()
	// The admin is the namespace owner. On Onyx a package's init runs when an approver
	// enables it, so the transaction signer at that moment is the approver, not the deployer.
	// The path is gno.land/r/<deployer address>/proctor/v1 (PRD D4), so read it from there.
	admin = namespaceAddress(self)
	if admin != "" {
		curators.Set(admin.String(), true)
	}
}

// namespaceAddress returns the address in a "gno.land/r/<g1…>/…" path, or "".
func namespaceAddress(pkgPath string) address {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 {
		return ""
	}
	a := address(parts[2])
	if !a.IsValid() {
		return ""
	}
	return a
}

// --- admin and curators ---------------------------------------------------------------

func assertAdmin(caller address) {
	if admin == "" || caller != admin {
		panic(ErrNotAdmin)
	}
}

// AddCurator lets addr set verdicts on reported realms. Admin only.
func AddCurator(cur realm, addr address) {
	guard.MasterOnly()
	assertAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic(ErrBadAddress)
	}
	curators.Set(addr.String(), true)
	chain.Emit("CuratorAdded", "by", admin.String(), "curator", addr.String())
}

// RemoveCurator takes curator rights away from addr. Admin only.
func RemoveCurator(cur realm, addr address) {
	guard.MasterOnly()
	assertAdmin(cur.Previous().Address())
	curators.Remove(addr.String())
	chain.Emit("CuratorRemoved", "by", admin.String(), "curator", addr.String())
}

// IsCurator reports whether addr can set verdicts.
func IsCurator(addr address) bool { return curators.Has(addr.String()) }

// Admin is the current admin.
func Admin() address { return admin }

// TransferAdmin proposes a new admin, who must call AcceptAdmin. Admin only.
func TransferAdmin(cur realm, to address) {
	guard.MasterOnly()
	assertAdmin(cur.Previous().Address())
	if !to.IsValid() {
		panic(ErrBadAddress)
	}
	pendingAdmin = to
}

// AcceptAdmin completes a transfer started with TransferAdmin.
func AcceptAdmin(cur realm) {
	guard.MasterOnly()
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic(ErrNotPendingAdmin)
	}
	old := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminChanged", "from", old.String(), "to", caller.String())
}

// Stats are the home page totals.
func Stats() Counters { return counters }
