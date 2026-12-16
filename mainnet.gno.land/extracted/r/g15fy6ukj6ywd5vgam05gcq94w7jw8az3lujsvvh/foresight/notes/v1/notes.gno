// Package notes is where Foresight publishes its previews.
//
// A preview ("fiscal note") says what a GovDAO proposal would do if it
// executed now: whether it succeeds, the red flags, the money that moves and
// the realm pages that change. Foresight computes it off chain, on a copy of
// mainnet; this realm stores what was claimed, by whom and against which
// state, along with the before/after Render text of each changed page, so the
// realm computes page diffs on chain with pagediff and anyone can re-run the
// same preview and compare digests.
//
// One publisher may publish the same proposal many times (a re-run after new
// blocks, a fixed fork). Each publish is a new version of that publisher's
// note; nothing is overwritten. A note series is the pair (proposal,
// publisher); /note/<series>/<version> addresses one version forever,
// /proposal/<id> shows the latest version of every publisher plus the on-chain
// page diffs, and /compare/<id> diffs disagreeing publishers' notes on chain.
//
// Only the admin and the poster allowlist may publish. The admin is an
// ownable address (transferable); posters are added and removed one at a
// time. The admin is always allowed to publish, even when not in the list.
//
// The realm reads gno.land/r/gov/dao directly (a pure, non-crossing lookup),
// so a proposal page exists as soon as GovDAO knows the proposal, even before
// anyone audits it, and every page carries the on-chain executor risk. Anyone,
// not just a poster, may Attest that an independent run of Foresight on a
// given fork produced a given report digest.
package notes

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/addrset/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/r/gov/dao"
)

const (
	// InitialAdmin is the realm's first admin. A realm cannot learn who
	// deployed it, so this address lives in the source: replace it with the
	// deployer's g1 address (or a multisig) before addpkg.
	InitialAdmin = address("g15fy6ukj6ywd5vgam05gcq94w7jw8az3lujsvvh")

	MaxTitle      = 160
	MaxNetwork    = 64
	MaxBody       = 16000
	MaxFlags      = 20
	MaxFlagLen    = 300
	DigestLen     = 64    // hex sha256 of the canonical report subset / of the fork state
	MaxVersions   = 50    // versions per (proposal, publisher); history is kept
	MaxPages      = 12    // changed realm pages stored per note
	MaxPageKey    = 200   // max bytes for one page key
	MaxPageText   = 8000  // max bytes for before or after Render text of one page
	MaxPageLines  = 400   // max lines for before or after Render text of one page (fits inside pagediff.MaxCells)
	MaxPagesBytes = 32000 // max total bytes of the encoded pages payload per note

	// MaxAttestersPerProposal caps how many distinct addresses may attest one
	// proposal, so the attestation list stays bounded and cheap to render.
	MaxAttestersPerProposal = 200
)

// Verdict is what the preview predicts.
type Verdict string

const (
	Succeeds Verdict = "succeeds"
	Fails    Verdict = "fails"
)

// Page holds the before and after Render text (or a compacted hunk window
// within storage limits) of one changed realm page. The realm computes the
// Markdown diff on chain with pagediff when rendering.
type Page struct {
	Key    string // e.g. "gno.land/r/sys/validators/v0:" or "chain:validators"
	Before string // rendered page before the proposal (empty if appeared)
	After  string // rendered page after the proposal (empty if disappeared)
}

// Note is one version of one publisher's preview of one proposal.
type Note struct {
	ID         int      // note series id: one series per (proposal, publisher)
	Version    int      // 1-based; a re-run appends, never overwrites
	Proposal   int64    // GovDAO proposal id on the simulated network
	Title      string   // short proposal title, for lists
	Publisher  address  // who is making the claim
	Network    string   // chain the copy was made from, e.g. "gnoland-1"
	SimHeight  int64    // height of the copy the preview ran at
	ForkDigest string   // sha256 of the fork's base state
	PostedAt   int64    // height on this chain, when the note was posted
	Verdict    Verdict  // succeeds or fails
	Flags      []string // "high: Changes the validator set"
	Body       string   // markdown fiscal note summary (verdict, flags, balances)
	Digest     string   // sha256 of the canonical report subset (outcome, flags, page diffs, balance deltas; not title or heights)
	Pages      []Page   // before/after Render text of each changed page, diffed on chain
}

// Series is one publisher's history of notes on one proposal.
type Series struct {
	ID        int
	Proposal  int64
	Publisher address
	Versions  []*Note
}

type activityRef struct {
	ID      int // series id
	Version int
}

var (
	series       []*Series
	seriesIndex  = map[string]int{}  // "<proposal>:<publisher>" -> index in series
	byProposal   = map[int64][]int{} // proposal -> series ids, first-seen order
	proposalSeen = map[int64]bool{}
	proposals    []int64 // order of first appearance
	recent       []activityRef
	posters      addrset.Set
	admin        = ownable.NewWithAddress(InitialAdmin)
)

// Admin returns the account that controls the poster allowlist.
func Admin() address {
	return admin.Owner()
}

// PosterCount returns how many addresses are on the allowlist.
func PosterCount() int {
	return posters.Size()
}

// Posters returns the allowlist in address order.
func Posters() []address {
	if posters.Size() == 0 {
		return nil
	}
	out := make([]address, 0, posters.Size())
	posters.IterateByOffset(0, posters.Size(), func(a address) bool {
		out = append(out, a)
		return false
	})
	return out
}

// AdminTransfer hands the realm to newAdmin. Only the current admin may call
// it; the ownable package emits OwnershipTransfer.
func AdminTransfer(cur realm, newAdmin address) error {
	if !newAdmin.IsValid() {
		panic("notes: invalid admin address")
	}
	return admin.TransferOwnership(0, cur, newAdmin)
}

// AdminAddPoster allows addr to publish notes.
func AdminAddPoster(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("notes: invalid poster address")
	}
	posters.Add(addr)
}

// AdminRemovePoster revokes addr's permission to publish.
func AdminRemovePoster(cur realm, addr address) {
	assertAdmin(cur)
	posters.Remove(addr)
}

func assertAdmin(cur realm) {
	admin.AssertOwnedBy(cur.Previous().Address())
}

func assertPoster(caller address) {
	if admin.OwnedBy(caller) || posters.Has(caller) {
		return
	}
	panic("notes: caller is not on the poster allowlist")
}

// Publish stores one version of a preview and returns its series id and
// version. Publishing the same proposal again as the same publisher appends
// a version; it never overwrites an earlier one.
//
// pages encodes zero or more before/after realm Render snapshots as
// length-prefixed records:
//
//	<key>\n<beforeLen> <afterLen>\n<beforeBytes><afterBytes>
//
// Empty pages means the proposal changed no rendered realm pages.
func Publish(cur realm, proposal int64, title, network string, simHeight int64, forkDigest, verdict, flags, body, digest, pages string) (int, int) {
	caller := cur.Previous().Address()
	assertPoster(caller)

	if proposal <= 0 {
		panic("notes: proposal id must be positive")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > MaxTitle || strings.ContainsAny(title, "\n\r") {
		panic("notes: title must be 1-" + strconv.Itoa(MaxTitle) + " chars on one line")
	}
	network = strings.TrimSpace(network)
	if network == "" || len(network) > MaxNetwork || strings.ContainsAny(network, " \n\r") || !isNetwork(network) {
		panic("notes: network must be 1-" + strconv.Itoa(MaxNetwork) + " chars of [a-z0-9._-]")
	}
	if simHeight <= 0 {
		panic("notes: simHeight must be positive")
	}
	checkDigest("forkDigest", forkDigest)
	checkDigest("digest", digest)
	if body == "" || len(body) > MaxBody {
		panic("notes: body must be 1-" + strconv.Itoa(MaxBody) + " bytes")
	}
	v := Verdict(verdict)
	if v != Succeeds && v != Fails {
		panic("notes: verdict must be succeeds or fails")
	}
	fl := parseFlags(flags)
	pg := parsePages(pages)

	key := strconv.FormatInt(proposal, 10) + ":" + caller.String()
	s, ok := seriesAt(key)
	if !ok {
		s = &Series{ID: len(series) + 1, Proposal: proposal, Publisher: caller}
		series = append(series, s)
		seriesIndex[key] = len(series) - 1
		if !proposalSeen[proposal] {
			proposalSeen[proposal] = true
			proposals = append(proposals, proposal)
		}
		byProposal[proposal] = append(byProposal[proposal], s.ID)
	}
	if len(s.Versions) >= MaxVersions {
		panic("notes: this publisher already has " + strconv.Itoa(MaxVersions) + " versions for this proposal")
	}

	n := &Note{
		ID: s.ID, Version: len(s.Versions) + 1, Proposal: proposal,
		Title: title, Publisher: caller, Network: network, SimHeight: simHeight,
		ForkDigest: forkDigest, PostedAt: runtime.ChainHeight(),
		Verdict: v, Flags: fl, Body: body, Digest: digest, Pages: pg,
	}
	s.Versions = append(s.Versions, n)
	recent = append(recent, activityRef{ID: n.ID, Version: n.Version})
	chain.Emit("NotePublished",
		"id", strconv.Itoa(n.ID),
		"version", strconv.Itoa(n.Version),
		"proposal", strconv.FormatInt(proposal, 10),
		"publisher", caller.String(),
		"verdict", string(v),
		"forkDigest", forkDigest,
		"digest", digest,
		"pages", strconv.Itoa(len(pg)),
	)
	return n.ID, n.Version
}

func seriesAt(key string) (*Series, bool) {
	i, ok := seriesIndex[key]
	if !ok {
		return nil, false
	}
	return series[i], true
}

// Risk levels reported for an executor realm on chain.
const (
	RiskHigh = "HIGH"
	RiskMed  = "MED"
)

// DAOProposal is the lightweight view of a live gno.land/r/gov/dao proposal.
type DAOProposal struct {
	Exists        bool
	Title         string
	Author        address
	ExecutorRealm string
}

// lookupDAOProposal is a variable so tests can stub the live DAO. On mainnet
// it is a pure, non-crossing read of gno.land/r/gov/dao's own state.
var lookupDAOProposal = defaultLookupDAOProposal

func defaultLookupDAOProposal(id int64) DAOProposal {
	if id < 0 {
		return DAOProposal{}
	}
	// GetProposal errors when the DAO is uninitialized or the id is unknown.
	p, err := dao.GetProposal(dao.ProposalID(id))
	if err != nil || p == nil {
		return DAOProposal{}
	}
	return DAOProposal{
		Exists:        true,
		Title:         p.Title(),
		Author:        p.Author(),
		ExecutorRealm: p.ExecutorCreationRealm(),
	}
}

// onchainExecutorRisk scores the realm that created a proposal's executor:
// HIGH can rewrite consensus, params, names, users or GovDAO itself; MED is a
// third-party realm. Other core realms score empty (no flag).
func onchainExecutorRisk(realmPath string) (severity, reason string) {
	p := strings.TrimSpace(realmPath)
	if i := strings.IndexByte(p, ':'); i >= 0 {
		p = strings.TrimSpace(p[:i])
	}
	p = strings.TrimSuffix(p, "/")
	if p == "" {
		return "", ""
	}
	switch {
	case matchesRealm(p, "gno.land/r/sys/params"):
		return RiskHigh, "can change chain-wide parameters"
	case matchesRealm(p, "gno.land/r/sys/validators"):
		return RiskHigh, "can change the validator set"
	case matchesRealm(p, "gno.land/r/gov/dao/impl"):
		return RiskHigh, "can replace the GovDAO implementation"
	case matchesRealm(p, "gno.land/r/gov/dao/memberstore"):
		return RiskHigh, "can rewrite GovDAO membership"
	case matchesRealm(p, "gno.land/r/gov/dao/treasury"):
		return RiskHigh, "can move treasury funds"
	case matchesRealm(p, "gno.land/r/sys/names"):
		return RiskHigh, "can change name registrations"
	case matchesRealm(p, "gno.land/r/sys/users"):
		return RiskHigh, "can change user registrations"
	}
	if matchesRealm(p, "gno.land/r/sys") || matchesRealm(p, "gno.land/r/gov/dao") {
		return "", ""
	}
	return RiskMed, "third-party executor realm: read its code before voting"
}

// matchesRealm: p is base or a versioned path under it (impl and impl/v0).
func matchesRealm(p, base string) bool {
	return p == base || strings.HasPrefix(p, base+"/")
}

// Attestation is one address's claim that its Foresight run on forkDigest
// produced digest for proposal.
type Attestation struct {
	Proposal   int64
	Attester   address
	ForkDigest string
	Digest     string
	PostedAt   int64
}

var (
	attestations = map[int64][]Attestation{} // proposal -> attesters, first-seen order
	attestIndex  = map[string]int{}          // "<proposal>:<attester>" -> index in that slice
)

// Attest records that the caller's own Foresight run on forkDigest produced
// digest for proposal. Anyone may attest (no allowlist); the proposal must
// already have a note, so strangers cannot invent ids. Re-attesting replaces
// the caller's own entry in place.
func Attest(cur realm, proposal int64, forkDigest, digest string) {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("notes: invalid caller address")
	}
	if proposal <= 0 {
		panic("notes: proposal id must be positive")
	}
	if !proposalSeen[proposal] {
		panic("notes: no notes for this proposal yet")
	}
	checkDigest("forkDigest", forkDigest)
	checkDigest("digest", digest)

	key := strconv.FormatInt(proposal, 10) + ":" + caller.String()
	list := attestations[proposal]
	if i, ok := attestIndex[key]; ok {
		list[i].ForkDigest = forkDigest
		list[i].Digest = digest
		list[i].PostedAt = runtime.ChainHeight()
	} else {
		if len(list) >= MaxAttestersPerProposal {
			panic("notes: this proposal already has " + strconv.Itoa(MaxAttestersPerProposal) + " attesters")
		}
		list = append(list, Attestation{
			Proposal: proposal, Attester: caller,
			ForkDigest: forkDigest, Digest: digest, PostedAt: runtime.ChainHeight(),
		})
		attestIndex[key] = len(list) - 1
		attestations[proposal] = list
	}
	chain.Emit("NoteAttested",
		"proposal", strconv.FormatInt(proposal, 10),
		"attester", caller.String(),
		"forkDigest", forkDigest,
		"digest", digest,
	)
}

// Attestations returns a defensive copy on proposal, in first-attested order.
func Attestations(proposal int64) []Attestation {
	list := attestations[proposal]
	if len(list) == 0 {
		return nil
	}
	return append([]Attestation(nil), list...)
}

// AttestationCount counts attesters on proposal whose digest matches.
func AttestationCount(proposal int64, digest string) int {
	n := 0
	for _, a := range attestations[proposal] {
		if a.Digest == digest {
			n++
		}
	}
	return n
}

// AttesterCount returns how many distinct addresses have attested proposal.
func AttesterCount(proposal int64) int {
	return len(attestations[proposal])
}

// Get returns a copy of one version of note id. version <= 0 means latest.
func Get(id, version int) (Note, bool) {
	if id < 1 || id > len(series) {
		return Note{}, false
	}
	s := series[id-1]
	if version <= 0 {
		version = len(s.Versions)
	}
	if version < 1 || version > len(s.Versions) {
		return Note{}, false
	}
	return copyNote(s.Versions[version-1]), true
}

// Latest returns the newest version of note id.
func Latest(id int) (Note, bool) {
	return Get(id, 0)
}

// Versions returns how many versions note id has (0 if unknown).
func Versions(id int) int {
	if id < 1 || id > len(series) {
		return 0
	}
	return len(series[id-1].Versions)
}

// ForProposal returns the latest version of every publisher's note on p,
// in the order publishers first posted.
func ForProposal(p int64) []Note {
	ids := byProposal[p]
	out := make([]Note, 0, len(ids))
	for _, id := range ids {
		if n, ok := Latest(id); ok {
			out = append(out, n)
		}
	}
	return out
}

// Agreement reports how many publishers have a latest note on p and how many
// distinct report digests those latest notes carry. 1 means they agree.
func Agreement(p int64) (notes, results int) {
	seen := map[string]bool{}
	for _, id := range byProposal[p] {
		if len(series[id-1].Versions) == 0 {
			continue
		}
		n := series[id-1].Versions[len(series[id-1].Versions)-1]
		seen[n.Digest] = true
		notes++
	}
	return notes, len(seen)
}

// NoteCount returns how many note versions are stored.
func NoteCount() int {
	n := 0
	for _, s := range series {
		n += len(s.Versions)
	}
	return n
}

// ProposalCount returns how many proposals have at least one note.
func ProposalCount() int {
	return len(proposals)
}

func copyNote(n *Note) Note {
	c := *n
	c.Flags = append([]string(nil), n.Flags...)
	c.Pages = append([]Page(nil), n.Pages...)
	return c
}

func parseFlags(flags string) []string {
	var out []string
	for _, f := range strings.Split(flags, "\n") {
		f = strings.TrimSpace(f)
		if f == "" {
			continue
		}
		if len(f) > MaxFlagLen {
			panic("notes: flag over " + strconv.Itoa(MaxFlagLen) + " bytes")
		}
		out = append(out, f)
	}
	if len(out) > MaxFlags {
		panic("notes: over " + strconv.Itoa(MaxFlags) + " flags")
	}
	return out
}

// parsePages decodes length-prefixed before/after page snapshots and enforces
// all realm size and line caps so on-chain Render diffs stay strictly bounded.
func parsePages(raw string) []Page {
	if raw == "" {
		return nil
	}
	if len(raw) > MaxPagesBytes {
		panic("notes: pages over " + strconv.Itoa(MaxPagesBytes) + " bytes")
	}
	var out []Page
	seen := map[string]bool{}
	rest := raw
	for len(rest) > 0 {
		if len(out) >= MaxPages {
			panic("notes: over " + strconv.Itoa(MaxPages) + " pages")
		}
		nl := strings.IndexByte(rest, '\n')
		if nl < 0 {
			panic("notes: malformed pages header")
		}
		key := strings.TrimSpace(rest[:nl])
		rest = rest[nl+1:]
		if key == "" || len(key) > MaxPageKey || strings.ContainsAny(key, "\r") {
			panic("notes: page key must be 1-" + strconv.Itoa(MaxPageKey) + " chars on one line")
		}
		if seen[key] {
			panic("notes: duplicate page key")
		}
		seen[key] = true

		nl = strings.IndexByte(rest, '\n')
		if nl < 0 {
			panic("notes: malformed page lengths")
		}
		lenLine := rest[:nl]
		rest = rest[nl+1:]
		bStr, aStr, ok := strings.Cut(lenLine, " ")
		if !ok {
			panic("notes: malformed page lengths")
		}
		bLen, err1 := strconv.Atoi(bStr)
		aLen, err2 := strconv.Atoi(aStr)
		if err1 != nil || err2 != nil || bLen < 0 || aLen < 0 {
			panic("notes: invalid page lengths")
		}
		if bLen > MaxPageText || aLen > MaxPageText {
			panic("notes: page text over " + strconv.Itoa(MaxPageText) + " bytes")
		}
		if bLen+aLen > len(rest) {
			panic("notes: truncated page payload")
		}
		before := rest[:bLen]
		rest = rest[bLen:]
		after := rest[:aLen]
		rest = rest[aLen:]
		if before == after {
			panic("notes: page before and after are identical")
		}
		if countLines(before) > MaxPageLines || countLines(after) > MaxPageLines {
			panic("notes: page over " + strconv.Itoa(MaxPageLines) + " lines")
		}
		out = append(out, Page{Key: key, Before: before, After: after})
	}
	return out
}

func countLines(s string) int {
	if s == "" {
		return 0
	}
	s = strings.TrimSuffix(s, "\n")
	return strings.Count(s, "\n") + 1
}

func checkDigest(name, s string) {
	if len(s) != DigestLen || !isHex(s) {
		panic("notes: " + name + " must be 64 lowercase hex chars")
	}
}

func isHex(s string) bool {
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// isNetwork keeps chain ids to characters that cannot break a markdown link
// or table cell: gnoland-1, onyx-1, local-dev.
func isNetwork(s string) bool {
	for _, c := range s {
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_' {
			continue
		}
		return false
	}
	return true
}
