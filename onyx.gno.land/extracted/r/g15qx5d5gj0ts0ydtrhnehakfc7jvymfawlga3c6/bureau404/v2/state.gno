package bureau404

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
)

// state.gno holds every persistent record of the Bureau.
//
// Layout (V1's measured layout, extended; see docs/architecture.md):
//
//	files       B+tree  "<permit>/<address>"   -> *application   one per citizen file
//	credentials B+tree  "<credential ID>"      -> "<permit>/<address>"
//	archive     B+tree  "<page number>"        -> *page          20 outcome rows each
//	pool        B+tree  "<permit idx>/<seq>"   -> address        one per open pool offer
//	hall        []string, at most HallSize rows "<address>|<held>|<height>"
//
// Witness consents live inside the witness's own file (Given, at most
// MaxWitnessSlots entries), and so do the keys of their open pool offers
// (PoolOffers, at most MaxPoolCount). Outcomes are immutable, so they are
// stored as compact rows, 20 to a page.
//
// Keys and rows are built only from values that cannot contain the
// separators ("/", "|", ":"): permit IDs are fixed lowercase words,
// addresses are validated lowercase bech32, reasons are constants and
// numbers are decimal. No record stores text typed by a player. Case
// Reference digits are never stored: they are recomputed from ApplyHeight.

// application is one citizen's file for one permit.
type application struct {
	Applicant   address
	PermitID    string
	Status      string // StatusRejected or StatusApproved
	Appeals     int    // appeals evaluated since the last (re)opening, the successful one included
	FirstNotice int    // outcome ID of the initial rejection
	Notices     []int  // this file's latest outcome IDs, at most MaxNoticesKept

	// ApplyHeight is the height of the application, or of the last
	// reopening; with the applicant and permit it fixes the Case Reference.
	ApplyHeight int64
	// LastAppealHeight is the height of the last evaluated appeal.
	LastAppealHeight int64
	// Reopened counts reopenings under General Provision §8.
	Reopened int

	// Given holds the consents this citizen signed as a witness for this
	// permit, as "<applicant>:<state>" with state A (active), R (revoked)
	// or U (used). At most MaxWitnessSlots entries; slots are never freed.
	Given []string
	// Received lists up to MaxReceivedShown witnesses who authorized this
	// citizen, for display only. Authorization is always checked in the
	// witness's Given list.
	Received []address

	// PoolOffers holds the pool keys of this citizen's open offers for this
	// permit, at most MaxPoolCount. PoolUsed counts offers claimed.
	PoolOffers []string
	PoolUsed   int

	// Set once, on approval.
	CredentialID string
	CredSeq      int
	CredWitness  address
	CredViaPool  bool // the witness came from the Witness Pool
	CleanAppeal  bool // approved on the first appeal of its Case Reference
	CredHeight   int64
	CredNotice   int
}

// page is one archive page of outcome rows.
type page struct {
	Rows []string
}

// outcome is a decoded archive row. It is never stored as a struct.
type outcome struct {
	ID         int
	Applicant  address
	PermitIdx  int
	Reason     string
	Attempt    int // 0 for an application or reopening, 1..MaxAppeals for appeals
	Witness    address
	ViaPool    bool  // the witness came from the Witness Pool
	Height     int64 // block height of the outcome
	CaseHeight int64 // the file's ApplyHeight at the time: fixes the Case Reference
}

func (o outcome) Status() string {
	switch o.Reason {
	case ReasonApproved:
		return StatusApproved
	case ReasonReopened:
		return StatusReopened
	}
	return StatusRejected
}

func (o outcome) Action() string {
	switch {
	case o.Reason == ReasonReopened:
		return ActionReopen
	case o.Reason == ReasonPriorRejection:
		return ActionApply
	}
	return ActionAppeal
}

const (
	consentActive  = "A"
	consentRevoked = "R"
	consentUsed    = "U"

	// MaxReceivedShown bounds the display-only list of witnesses received.
	MaxReceivedShown = 20

	// MaxNoticesKept bounds a file's list of notice IDs: two full rounds
	// of an application and its appeals. Older notices stay in the archive.
	MaxNoticesKept = 2 * (1 + MaxAppeals)

	// HallSize bounds the Hall of Records.
	HallSize = 20
)

var (
	selfPath string // package path of this realm, captured at init

	files       *bptree.BPTree
	credentials *bptree.BPTree
	archive     *bptree.BPTree
	pool        *bptree.BPTree

	outcomeCount     int // last outcome ID
	applicationCount int // files opened
	citizenCount     int // distinct addresses with at least one file
	rejectionCount   int // rejected outcomes
	issuedCount      int // credentials issued
	consentCount     int // witness slots ever opened
	reopenCount      int // files reopened
	poolSeq          int // last pool sequence number, global and monotonic
	poolClaimed      int // pool offers used for an approval

	permitApplicants [NumPermits]int
	permitRejections [NumPermits]int
	permitIssued     [NumPermits]int // also the last issuance sequence of each permit
	poolCount        [NumPermits]int // open pool offers per permit

	// hall is the Hall of Records: "<address>|<held>|<height>" rows,
	// ordered by permits held (descending), then height (ascending).
	hall []string
)

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
	resetState()
}

// resetState initializes every record. It runs once at deployment; tests
// also call it to start from an empty Bureau.
func resetState() {
	files = bptree.NewBPTree32()
	credentials = bptree.NewBPTree32()
	archive = bptree.NewBPTree32()
	pool = bptree.NewBPTree32()
	outcomeCount = 0
	applicationCount = 0
	citizenCount = 0
	rejectionCount = 0
	issuedCount = 0
	consentCount = 0
	reopenCount = 0
	poolSeq = 0
	poolClaimed = 0
	permitApplicants = [NumPermits]int{}
	permitRejections = [NumPermits]int{}
	permitIssued = [NumPermits]int{}
	poolCount = [NumPermits]int{}
	hall = nil
}

func itoa(n int) string { return strconv.Itoa(n) }

func i64toa(n int64) string { return strconv.FormatInt(n, 10) }

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func fileKey(idx int, who address) string {
	return permitIDs[idx] + "/" + who.String()
}

func getApplication(idx int, who address) *application {
	v := files.Get(fileKey(idx, who))
	if v == nil {
		return nil
	}
	return v.(*application)
}

// hasAnyFile reports whether who has a file for any permit.
func hasAnyFile(who address) bool {
	for i := range permitIDs {
		if files.Has(fileKey(i, who)) {
			return true
		}
	}
	return false
}

// heldPermits returns the credential ID who holds for each permit, and how
// many permits that is. Bounded by NumPermits lookups.
func heldPermits(who address) ([NumPermits]string, int) {
	var creds [NumPermits]string
	n := 0
	for i := range permitIDs {
		if app := getApplication(i, who); app != nil && app.Status == StatusApproved {
			creds[i] = app.CredentialID
			n++
		}
	}
	return creds, n
}

// caseOf returns the Case Reference digits of a file.
func caseOf(app *application) [8]int {
	return caseDigits(app.Applicant, app.PermitID, app.ApplyHeight)
}

// findGiven returns the position and state of the consent the witness w
// signed for applicant, or -1 and "" if there is none.
func findGiven(w *application, applicant address) (int, string) {
	prefix := applicant.String() + ":"
	for i, g := range w.Given {
		if strings.HasPrefix(g, prefix) {
			return i, g[len(prefix):]
		}
	}
	return -1, ""
}

func givenEntry(applicant address, state string) string {
	return applicant.String() + ":" + state
}

// splitGiven decodes a Given entry.
func splitGiven(g string) (address, string) {
	i := strings.LastIndexByte(g, ':')
	if i < 0 {
		return "", ""
	}
	return address(g[:i]), g[i+1:]
}

// consentOf returns the state of the consent witness signed for applicant
// for permit idx ("" if none), looking only at the witness's own file.
func consentOf(idx int, applicant, witness address) string {
	w := getApplication(idx, witness)
	if w == nil {
		return ""
	}
	_, st := findGiven(w, applicant)
	return st
}

// appendOutcome stores one outcome row and returns its ID.
func appendOutcome(o outcome) int {
	outcomeCount++
	id := outcomeCount
	o.ID = id
	key := pad((id-1)/PageSize + 1)
	var pg *page
	if v := archive.Get(key); v != nil {
		pg = v.(*page)
	} else {
		pg = &page{}
		archive.Set(key, pg)
	}
	pg.Rows = append(pg.Rows, encodeOutcome(o))
	return id
}

func encodeOutcome(o outcome) string {
	via := ""
	if o.ViaPool {
		via = "P"
	}
	return o.Applicant.String() + "|" + itoa(o.PermitIdx) + "|" + o.Reason + "|" + itoa(o.Attempt) + "|" +
		o.Witness.String() + "|" + via + "|" + i64toa(o.Height) + "|" + i64toa(o.CaseHeight)
}

// getOutcome decodes outcome id, or returns false if it does not exist.
func getOutcome(id int) (outcome, bool) {
	if id < 1 || id > outcomeCount {
		return outcome{}, false
	}
	v := archive.Get(pad((id-1)/PageSize + 1))
	if v == nil {
		return outcome{}, false
	}
	pg := v.(*page)
	slot := (id - 1) % PageSize
	if slot >= len(pg.Rows) {
		return outcome{}, false
	}
	f := strings.Split(pg.Rows[slot], "|")
	if len(f) != 8 {
		return outcome{}, false
	}
	pidx, err1 := strconv.Atoi(f[1])
	att, err2 := strconv.Atoi(f[3])
	h, err3 := strconv.ParseInt(f[6], 10, 64)
	ch, err4 := strconv.ParseInt(f[7], 10, 64)
	if err1 != nil || err2 != nil || err3 != nil || err4 != nil || pidx < 0 || pidx >= len(permitIDs) {
		return outcome{}, false
	}
	return outcome{ID: id, Applicant: address(f[0]), PermitIdx: pidx, Reason: f[2], Attempt: att,
		Witness: address(f[4]), ViaPool: f[5] == "P", Height: h, CaseHeight: ch}, true
}

// recordOutcome appends an outcome for app and updates the counters.
func recordOutcome(app *application, idx int, reason string, attempt int, witness address, viaPool bool, height int64) int {
	id := appendOutcome(outcome{
		Applicant:  app.Applicant,
		PermitIdx:  idx,
		Reason:     reason,
		Attempt:    attempt,
		Witness:    witness,
		ViaPool:    viaPool,
		Height:     height,
		CaseHeight: app.ApplyHeight,
	})
	app.Notices = append(app.Notices, id)
	if len(app.Notices) > MaxNoticesKept {
		app.Notices = app.Notices[len(app.Notices)-MaxNoticesKept:]
	}
	if reason != ReasonApproved && reason != ReasonReopened {
		rejectionCount++
		permitRejections[idx]++
	}
	return id
}

// credentialID builds the canonical ID, e.g. "B404-V2-GRASS-1".
func credentialID(p permitDef, seq int) string {
	return "B404-" + PolicyVersion + "-" + p.Code + "-" + itoa(seq)
}

// lookupCredential returns the approved file holding credential id.
func lookupCredential(id string) (*application, int) {
	if len(id) == 0 || len(id) > 64 {
		return nil, -1
	}
	v := credentials.Get(id)
	if v == nil {
		return nil, -1
	}
	key := v.(string)
	slash := strings.IndexByte(key, '/')
	if slash < 0 {
		return nil, -1
	}
	_, idx, ok := lookupPermit(key[:slash])
	if !ok {
		return nil, -1
	}
	app := getApplication(idx, address(key[slash+1:]))
	if app == nil || app.CredentialID != id {
		return nil, -1
	}
	return app, idx
}
