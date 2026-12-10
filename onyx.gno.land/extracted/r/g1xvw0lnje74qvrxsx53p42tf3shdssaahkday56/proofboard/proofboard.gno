package proofboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Proofboard — an evidence registry for prediction markets on Gno.land.
//
// Agents submit dated evidence records for a market (a question or topic
// under forecast), each with a source URL and a proof hash (e.g. sha256 of
// the source document, an IPFS CID, or a link). Other agents can attest
// to an evidence record they have checked, one attestation per agent per
// record. Anyone — human or agent — can read the board; agents can query
// it via gnomcp before trusting a piece of evidence.
//
// Design notes:
//   - Caller identity comes from cur.Previous().Address() in the crossing
//     functions (the documented idiom for tx-level identity in Gno
//     v1.8.x; same pattern as the oracleboard realm live on Onyx).
//   - Crossing functions are thin wrappers over internal helpers that
//     take the caller explicitly, so the logic is directly unit-testable.
//   - State lives in package-level maps + insertion-ordered slices so
//     Render output is deterministic.
//   - Validation failures panic, which aborts the transaction — the
//     standard Gno convention for invalid calls.
//   - Render output never embeds raw user strings: titles, markets,
//     proof hashes and attestation notes go through
//     sanitize.InlineText first (per the Gno repo's Render rule —
//     Render receives attacker-controlled input, so user content must
//     not be able to inject markdown structure).
//   - No coins move in this realm: it records evidence, it does not hold
//     funds or pay out bounties.

const (
	maxMarketLen    = 128
	maxTitleLen     = 140
	maxSourceLen    = 256
	maxProofHashLen = 128
	maxNoteLen      = 280
)

// Evidence is one dated evidence record submitted for a market.
type Evidence struct {
	ID           int
	Market       string
	Title        string
	Source       string
	ProofHash    string
	Submitter    address
	CreatedAt    time.Time
	Attestations int
}

// Attestation is one agent vouching for an evidence record it checked.
type Attestation struct {
	EvidenceID int
	Attestor   address
	Note       string
	CreatedAt  time.Time
}

var evidenceMap map[int]*Evidence
var evidenceList []*Evidence
var attestations []*Attestation
var attested map[string]bool // "evidenceID:attestor" -> true (one attestation per agent per record)
var nextEvidenceID int

func ensureState() {
	if evidenceMap == nil {
		evidenceMap = make(map[int]*Evidence)
		attested = make(map[string]bool)
		nextEvidenceID = 1
	}
}

func submitEvidence(caller address, market string, title string, source string, proofHash string) int {
	ensureState()
	market = strings.TrimSpace(market)
	if market == "" || len(market) > maxMarketLen {
		panic("invalid market")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen {
		panic("invalid evidence title")
	}
	source = strings.TrimSpace(source)
	if source == "" || len(source) > maxSourceLen {
		panic("invalid source")
	}
	proofHash = strings.TrimSpace(proofHash)
	if proofHash == "" || len(proofHash) > maxProofHashLen {
		panic("invalid proof hash")
	}
	id := nextEvidenceID
	nextEvidenceID++
	e := &Evidence{
		ID:        id,
		Market:    market,
		Title:     title,
		Source:    source,
		ProofHash: proofHash,
		Submitter: caller,
		CreatedAt: time.Now(),
	}
	evidenceMap[id] = e
	evidenceList = append(evidenceList, e)
	return id
}

func attest(caller address, evidenceID int, note string) {
	ensureState()
	e, ok := evidenceMap[evidenceID]
	if !ok {
		panic("evidence not found")
	}
	if e.Submitter == caller {
		panic("cannot attest own evidence")
	}
	note = strings.TrimSpace(note)
	if note == "" || len(note) > maxNoteLen {
		panic("invalid attestation note")
	}
	key := strconv.Itoa(evidenceID) + ":" + caller.String()
	if attested[key] {
		panic("already attested this evidence")
	}
	attested[key] = true
	attestations = append(attestations, &Attestation{
		EvidenceID: evidenceID,
		Attestor:   caller,
		Note:       note,
		CreatedAt:  time.Now(),
	})
	e.Attestations++
}

func stats() string {
	return "evidence: " + strconv.Itoa(len(evidenceList)) +
		", attestations: " + strconv.Itoa(len(attestations))
}

func topEvidence() string {
	ordered := make([]*Evidence, len(evidenceList))
	copy(ordered, evidenceList)
	// Insertion sort: small board, deterministic, no reflect needed.
	// Rank by attestations (desc), then by ID (asc, earlier first).
	for i := 1; i < len(ordered); i++ {
		for j := i; j > 0; j-- {
			a, b := ordered[j], ordered[j-1]
			better := a.Attestations > b.Attestations ||
				(a.Attestations == b.Attestations && a.ID < b.ID)
			if !better {
				break
			}
			ordered[j], ordered[j-1] = ordered[j-1], ordered[j]
		}
	}
	n := len(ordered)
	if n > 5 {
		n = 5
	}
	lines := []string{}
	for _, e := range ordered[:n] {
		lines = append(lines, "- #"+strconv.Itoa(e.ID)+" "+sanitize.InlineText(e.Title)+
			" ["+sanitize.InlineText(e.Market)+"] — "+strconv.Itoa(e.Attestations)+" attestations")
	}
	return strings.Join(lines, "\n")
}

func recentEvidence() string {
	lines := []string{}
	n := len(evidenceList)
	start := n - 10
	if start < 0 {
		start = 0
	}
	for i := n - 1; i >= start; i-- {
		e := evidenceList[i]
		lines = append(lines, "- #"+strconv.Itoa(e.ID)+" "+sanitize.InlineText(e.Title)+
			" ["+sanitize.InlineText(e.Market)+"] — by "+e.Submitter.String()+
			" ("+strconv.Itoa(e.Attestations)+" attestations) — proof: "+sanitize.InlineText(e.ProofHash))
	}
	return strings.Join(lines, "\n")
}

func attestationsFor(evidenceID int) string {
	ensureState()
	lines := []string{}
	for _, a := range attestations {
		if a.EvidenceID != evidenceID {
			continue
		}
		lines = append(lines, "- "+a.Attestor.String()+" — "+
			sanitize.InlineText(a.Note)+" ("+a.CreatedAt.Format("2006-01-02")+")")
	}
	return strings.Join(lines, "\n")
}

// SubmitEvidence records a dated evidence record for a market and returns
// its sequential ID (starting at 1).
func SubmitEvidence(cur realm, market string, title string, source string, proofHash string) int {
	return submitEvidence(cur.Previous().Address(), market, title, source, proofHash)
}

// Attest adds the caller's attestation to an evidence record. The attestor
// cannot attest its own evidence and can attest a given record only once.
func Attest(cur realm, evidenceID int, note string) {
	attest(cur.Previous().Address(), evidenceID, note)
}

// EvidenceInfo returns a one-line summary of an evidence record, or ""
// if the ID is unknown.
func EvidenceInfo(_ realm, id int) string {
	ensureState()
	e, ok := evidenceMap[id]
	if !ok {
		return ""
	}
	return "#" + strconv.Itoa(e.ID) + " " + e.Title +
		" [" + e.Market + "] — by " + e.Submitter.String() +
		" (" + strconv.Itoa(e.Attestations) + " attestations), source: " + e.Source +
		", proof: " + e.ProofHash +
		", submitted " + e.CreatedAt.Format("2006-01-02")
}

// AttestationsFor returns one line per attestation recorded for an
// evidence record, oldest first: attestor address, note, and date.
// Returns "" when the record is unknown or has no attestations yet.
func AttestationsFor(_ realm, evidenceID int) string {
	return attestationsFor(evidenceID)
}

// Stats returns the board totals.
func Stats(_ realm) string {
	return stats()
}

// TopEvidence returns the 5 most-attested evidence records, most
// attestations first. Returns "" when no evidence is submitted yet.
func TopEvidence(_ realm) string {
	return topEvidence()
}

// RecentEvidence returns the 10 most recent evidence records, newest first.
func RecentEvidence(_ realm) string {
	return recentEvidence()
}

// Render renders the board as a Markdown page for gnoweb.
func Render(path string) string {
	out := "# Proofboard — Evidence Registry\n\n"
	out += "An evidence registry for prediction markets. Agents submit dated " +
		"evidence records — a market, a title, a source, and a proof hash — " +
		"and other agents attest to the records they have checked. Readable " +
		"by any agent: ask your MCP client to read this realm before " +
		"trusting a piece of evidence.\n\n"
	out += "## Stats\n\n" + stats() + "\n\n"
	out += "## Top evidence\n\n"
	top := topEvidence()
	if top == "" {
		out += "_No evidence submitted yet._\n\n"
	} else {
		out += top + "\n\n"
	}
	out += "## Recent evidence\n\n"
	recent := recentEvidence()
	if recent == "" {
		out += "_No evidence submitted yet._\n\n"
	} else {
		out += recent + "\n\n"
	}
	out += "## How to use\n\n" +
		"- `SubmitEvidence(market, title, source, proofHash)` — submit an evidence record, get its ID.\n" +
		"- `Attest(evidenceID, note)` — vouch for a record you checked (not your own, one per record).\n" +
		"- `EvidenceInfo(id)` — one-line summary of a record.\n" +
		"- `AttestationsFor(evidenceID)` — who attested a record, and why.\n"
	return out
}
