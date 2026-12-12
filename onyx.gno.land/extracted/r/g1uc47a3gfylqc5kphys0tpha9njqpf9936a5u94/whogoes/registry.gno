// Package whogoes is the Who Goes There registry: the gate ledger. Anyone may
// file an audit (a function × persona matrix of real tx hashes produced by
// `wgt audit`); only audits filed by a curator key are stamped and listed on
// the home page. The registry stores validated cell values only and builds every
// table and SVG itself — no filed markdown or SVG is ever rendered.
package whogoes

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Personas in display order: owner direct, stranger direct, stranger via hop,
// owner lured through a hostile realm, stranger via MsgRun.
var personas = [5]string{"P5", "P1", "P3", "P4", "P2"}

// Cell is one persona's verdict for one function.
type Cell struct {
	State   string   // ok | red | green | blocked | open | open-realm | grey | skip | n/a | latent (dev lanes only)
	Reason  string   // grey reason, blocked sub-reason + panic text, green panic text, n/a reason
	Refuser string   // package.function that raised the refusal panic
	Paths   []string // pkgpath each hash called (clone, hop or lure)
	Hashes  []string // base64 tx hashes; red and latent need exactly 2
	Lane    string   // must equal the audit's lane
	Class   string   // red (or a latent-only row): the red class
	Fix     string   // canonical fix line of the class, verbatim
}

// Row is one exported function.
type Row struct {
	Func        string
	Sig         string
	Cells       [5]Cell // personas order
	FixProof    string  // attack refused on a fixed clone
	FixBaseline string  // owner still gets in on a fixed clone
	Effect      []string
	Note        string // curator-only note on an open row; never changes a state
}

// Audit is one filed matrix.
type Audit struct {
	ID         uint64
	Target     string
	Kind       string // seeded | self | third-party
	SourceHash string
	Clones     []string
	Rewrites   []string
	Lane       string
	Commit     string
	Run        string
	Filer      address
	Curated    bool
	Height     int64
	Rows       []*Row // nil in storage: rebuilt from Payload by full()
	// Stored instead of the parsed rows (≈ 5× less storage): the validated
	// payload and the counts the home page lists.
	Payload                          string
	NRows, Red, Green, Blocked, Open, Grey, Latent int
}

// Demo is the curator's snapshot of one free-pint lure signature.
type Demo struct {
	Lane        string // chain id the signature was sent on (= the registry's chain)
	Token       string
	Lure        string
	Height      int64
	Hash        string
	AdminBefore address
	AdminAfter  address
	FiledAt     int64
}

var (
	admin    = address("g1uc47a3gfylqc5kphys0tpha9njqpf9936a5u94") // wgt-deployer
	curators = avl.NewTree()                                         // address → true
	audits   = avl.NewTree()                                         // zero-padded id → *Audit
	curated  = avl.NewTree()                                         // zero-padded id → *Audit, curator filings only: the home page walks this, so community filings can never raise its gas
	latest   = avl.NewTree()                                         // target → latest curated id
	lastID   uint64
	nCurated int
	demo     *Demo
	coverage string // A15 coverage line, built from validated counts
	covHead  string // its headline, shown above the collapsed full line on home
)

func init() { curators.Set(string(admin), true) }

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// FileAudit stores a `wgt1` payload from any signer. The filer is the chain-
// authenticated caller; the results are what the registry cannot verify, so
// only a curator's filing is stamped and listed on the home page.
func FileAudit(cur realm, payload string) uint64 {
	filer := cur.Previous().Address()
	a := parse(payload, runtime.ChainID())
	isCurated := curators.Has(string(filer))
	if !isCurated {
		for _, r := range a.Rows {
			if r.Note != "" {
				panic("payload: N lines (open-row notes) are curator-only")
			}
		}
	}
	a.Payload = payload
	a.NRows = len(a.Rows)
	a.Red, a.Green, a.Blocked, a.Open, a.Grey, a.Latent = counts(a)
	a.Rows, a.Clones, a.Rewrites = nil, nil, nil
	lastID++
	a.ID = lastID
	a.Filer = filer
	a.Curated = isCurated
	a.Height = runtime.ChainHeight()
	audits.Set(idKey(a.ID), a)
	if isCurated {
		nCurated++
		curated.Set(idKey(a.ID), a)
		latest.Set(a.Target, a.ID)
	}
	return a.ID
}

// AddCurator lets the registry admin add a curator key. The registry dogfoods
// its own guard (p/whogoes.MustBeCaller, kept in this realm as mustBeCaller):
// only the admin, as the direct caller, gets in.
func AddCurator(cur realm, a address) {
	mustBeCaller(admin, cur)
	if !a.IsValid() {
		panic("invalid address")
	}
	curators.Set(string(a), true)
}

// RecordDemo stores the free-pint signature (curator-only), so the home page
// keeps the proof after any later reset of the token. Payload:
// demo2|<lane>|<token>|<lure>|<height>|<hash>|<adminBefore>|<adminAfter>
// The lane must be this chain and the height no later than this block.
func RecordDemo(cur realm, payload string) {
	if !curators.Has(string(cur.Previous().Address())) {
		panic("refused: not a curator")
	}
	demo = parseDemo(payload, runtime.ChainID(), runtime.ChainHeight())
	demo.FiledAt = runtime.ChainHeight()
}

// RecordCoverage stores the A15 coverage counts (curator-only), from the local
// scans of sampled onyx-1 realms:
// cov1|sampled|cloneable|decidable|fullygrey|reds|opens|<b64 top grey reasons>
func RecordCoverage(cur realm, payload string) {
	if !curators.Has(string(cur.Previous().Address())) {
		panic("refused: not a curator")
	}
	f := strings.Split(payload, "|")
	if len(f) != 8 || f[0] != "cov1" {
		panic("coverage payload must be cov1|sampled|cloneable|decidable|fullygrey|reds|opens|top")
	}
	n := make([]string, 6)
	for i := 1; i <= 6; i++ {
		v, err := strconv.Atoi(f[i])
		if err != nil || v < 0 || v > 100000 {
			panic("coverage counts must be non-negative integers")
		}
		n[i-1] = strconv.Itoa(v)
	}
	top := text(1, f[7], true)
	coverage = "Of " + n[0] + " sampled live onyx-1 user realms (scanned as clones on the local lane, never on the originals): " + n[1] +
		" cloneable (single package, no r/ import) · " + n[2] + " with ≥ 1 decidable row · " + n[3] + " fully grey"
	if top != "" {
		coverage += " (" + top + ")"
	}
	coverage += " · " + n[4] + " let-in (red) cells · " + n[5] + " open cells — realm names withheld until their authors are told"
	covHead = "Of " + n[0] + " sampled live onyx-1 user realms, " + n[1] + " could be cloned and " + n[2] + " had a row a sandbox can decide: " +
		n[4] + " let-in (red) cells, " + n[5] + " open cells."
}

// IsCurator reports whether a may file curated audits and record the demo.
// Exported as a one-address getter so Who Goes There's own fingerprint sees
// AddCurator's effect when the registry audits itself.
func IsCurator(a address) bool { return curators.Has(string(a)) }

// Count is the number of filed audits (curated and community).
func Count() int { return audits.Size() }

// Latest is the newest curated audit id for a target (0 when none).
func Latest(target string) uint64 {
	v := latest.Get(target)
	if v == nil {
		return 0
	}
	return v.(uint64)
}

// CellState is the filed state of one cell ("" when absent).
func CellState(id uint64, fn string, persona string) string {
	a := get(id)
	if a == nil {
		return ""
	}
	a = full(a)
	for _, r := range a.Rows {
		if r.Func == fn {
			for i, p := range personas {
				if p == persona {
					return r.Cells[i].State
				}
			}
		}
	}
	return ""
}

// full re-parses a stored audit's payload (validated at filing) into rows.
func full(a *Audit) *Audit {
	p := parseP(a.Payload, a.Lane, false)
	p.ID, p.Filer, p.Curated, p.Height = a.ID, a.Filer, a.Curated, a.Height
	p.Payload, p.NRows, p.Red, p.Green, p.Blocked, p.Open, p.Grey, p.Latent = a.Payload, a.NRows, a.Red, a.Green, a.Blocked, a.Open, a.Grey, a.Latent
	return p
}

func get(id uint64) *Audit {
	v := audits.Get(idKey(id))
	if v == nil {
		return nil
	}
	return v.(*Audit)
}

// mustBeCaller is p/whogoes.MustBeCaller, kept in this realm: Onyx's package
// approver parks p/ packages whose functions take a realm value, so on Onyx the
// guard ships inside each realm that uses it. Same checks, same panic texts.
func mustBeCaller(want address, rlm realm) {
	if !rlm.IsCurrent() {
		panic("whogoes: refused: stale realm value")
	}
	if rlm.Previous().Address() != want {
		panic("whogoes: refused: not the caller")
	}
}
