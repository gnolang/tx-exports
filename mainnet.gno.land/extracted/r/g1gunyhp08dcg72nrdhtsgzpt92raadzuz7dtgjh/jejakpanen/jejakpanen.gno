// Package jejakpanen is a coffee-provenance registry for Indonesian coffee
// batches on Gno.land. "Jejak" is Indonesian for trail, "panen" for harvest:
// every batch carries a trail of four attestations — farmer, cooperative,
// processor, roaster — signed in that strict order by addresses the batch
// organizer designated at creation. No stage can be skipped, repeated, or
// signed by anyone else.
//
// Each attestation is hash-chained to the previous one (sha256), starting
// from a genesis hash that binds every recorded batch field: code, name,
// region, variety, harvest date, weight, organizer, all four designated
// actors, document hash and creation time (see genesisPreimage for the
// exact formula). Rewriting any hash-bound field — a genesis field or an
// attestation's stage, actor, location, note, document hash or timestamp —
// breaks the chain. Two recorded overlays are deliberately not hash-bound:
// the recall flag/reason/time and the demo label, plus block heights;
// VerifyChain says nothing about those. Anyone can recompute the chain in
// a browser via Render("verify/<CODE>") — no account, no wallet.
// VerifyChain does the same recomputation on-chain.
//
// The realm holds no money and has no escrow: every mutator rejects
// attached coins so funds can never get stuck here. History is append-only:
// there is no edit or delete, and the only terminal overlay is Recall, which
// the organizer can set once, with a reason, permanently visible.
//
// Demo data: SeedDemo (deployer only, once) writes three clearly labelled
// DEMO- batches so the trail can be explored before real cooperatives join.
// The DEMO- prefix is reserved — CreateBatch rejects it — so demo data can
// never masquerade as a real batch.
package jejakpanen

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// Input caps (INTERFACE.md FROZEN v1). All lengths are byte lengths.
const (
	maxBatches     = 500
	minCodeLen     = 4
	maxCodeLen     = 24
	maxNameLen     = 80
	maxRegionLen   = 60
	maxVarietyLen  = 60
	maxLocationLen = 80
	maxNoteLen     = 280
	maxReasonLen   = 280
	minWeightKg    = 1
	maxWeightKg    = 100000
	demoPrefix     = "DEMO-"
	homeListCap    = 50
	genesisDomain  = "jejakpanen/genesis"
	demoDocDomain  = "jejakpanen/demo"
	stageCount     = 4
	// zeroAddress is the bech32 zero address (g1 + 38 'q'). It is not a
	// valid checksum address and nobody holds a key for it, so it can
	// never attest a stage; rejected explicitly for a clear panic.
	zeroAddress = "g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"
)

// Stage indices, in mandatory attestation order.
const (
	StageFarmer      = 0
	StageCooperative = 1
	StageProcessor   = 2
	StageRoaster     = 3
)

var stageNames = [stageCount]string{"farmer", "cooperative", "processor", "roaster"}
var stageLabels = [stageCount]string{"Farmer (petani)", "Cooperative (koperasi)", "Processor", "Roaster"}

// Attestation is one signed stage claim. Hash chains it to PrevHash; see
// attestationPreimage for the exact bytes that are hashed.
type Attestation struct {
	Stage     int
	Actor     address
	Location  string
	Note      string
	DocHash   string // hex sha256 of the off-chain document/photo for this stage
	PrevHash  string
	Hash      string
	Timestamp int64 // unix seconds, chain time
	Height    int64
}

// Batch is one coffee lot and its attestation trail.
type Batch struct {
	Code          string
	Name          string
	Region        string
	Variety       string
	HarvestDate   string // YYYY-MM-DD
	WeightKg      int64
	DocHash       string // hex sha256 of the batch document
	Organizer     address
	Actors        [stageCount]address // designated signer per stage, all distinct
	CreatedAt     int64               // unix seconds, chain time
	CreatedHeight int64
	NextStage     int // 0..4; 4 = chain complete
	Recalled      bool
	RecallReason  string
	RecalledAt    int64
	HeadHash      string // genesis hash, then each attestation hash in turn
	Demo          bool
	Attestations  []Attestation
}

var (
	deployer   address // recorded in init; the only SeedDemo caller
	demoSeeded bool
	batches    = map[string]*Batch{}
	codes      []string // creation order, for deterministic listing
)

func init(cur realm) {
	deployer = cur.Previous().Address()
}

// ---------------------------------------------------------------------------
// Mutators (crossing functions)
// ---------------------------------------------------------------------------

// CreateBatch registers a new coffee batch and returns its code. The caller
// becomes the organizer: the only address that may later Recall the batch.
// The four actor addresses are the designated signers for the farmer,
// cooperative, processor and roaster stages; they must be valid g1 bech32
// addresses (checksum-checked), non-zero, pairwise distinct, and not this
// realm's own address — any of those would freeze the batch at a stage
// nobody can attest. The harvest date must be a real calendar date and not
// in the future (see validateHarvestDate). Codes are unique, 4-24 chars of
// A-Z0-9-, and may not use the reserved DEMO- prefix. Panics on any
// invalid input.
func CreateBatch(cur realm, code, name, region, variety, harvestDate string, weightKg int64, docHash string, farmer, cooperative, processor, roaster address) string {
	caller := requireUserCallNoCoins(cur)
	actors := [stageCount]address{farmer, cooperative, processor, roaster}
	b := newBatch(code, name, region, variety, harvestDate, weightKg, docHash, caller, actors, false, cur.Address())
	chain.Emit("BatchCreated",
		"code", b.Code,
		"organizer", b.Organizer.String(),
		"region", b.Region,
		"headHash", b.HeadHash,
	)
	return b.Code
}

// Attest signs the next stage of a batch and returns the new head hash.
// The caller must be the designated actor for exactly that stage: stages
// cannot be skipped, repeated, or signed out of order, and a recalled or
// completed batch accepts no further attestations.
func Attest(cur realm, code, location, note, docHash string) string {
	caller := requireUserCallNoCoins(cur)
	b := mustBatch(code)
	if b.Recalled {
		panic("jejakpanen: batch " + code + " is recalled; no further attestations")
	}
	if b.NextStage >= stageCount {
		panic("jejakpanen: batch " + code + " chain is already complete")
	}
	stage := b.NextStage
	if caller != b.Actors[stage] {
		panic("jejakpanen: stage " + stageNames[stage] + " of batch " + code +
			" must be attested by its designated actor " + b.Actors[stage].String())
	}
	att := appendAttestation(b, location, note, docHash)
	chain.Emit("Attested",
		"code", b.Code,
		"stage", stageNames[stage],
		"actor", att.Actor.String(),
		"hash", att.Hash,
	)
	return att.Hash
}

// Recall permanently marks a batch as recalled, with a public reason.
// Organizer only, irreversible, and the full history stays readable.
func Recall(cur realm, code, reason string) string {
	caller := requireUserCallNoCoins(cur)
	b := mustBatch(code)
	if caller != b.Organizer {
		panic("jejakpanen: only the organizer may recall batch " + code)
	}
	if b.Recalled {
		panic("jejakpanen: batch " + code + " is already recalled")
	}
	requireText("recall reason", reason, maxReasonLen)
	b.Recalled = true
	b.RecallReason = reason
	b.RecalledAt = time.Now().Unix()
	chain.Emit("Recalled",
		"code", b.Code,
		"organizer", caller.String(),
		"reason", reason,
	)
	return b.Code
}

// SeedDemo writes the three labelled demo batches (docs/seed-story.md) with
// complete four-stage trails. Deployer only, and only once: the first call
// seeds, later calls are a no-op returning the existing demo codes, so the
// effect happens exactly once and retries are safe. Demo attestations are
// written by this privileged bootstrap because the fictional demo actors
// hold no keys; their addresses are derived sub-addresses of this realm
// (unowned), and every demo batch is flagged Demo and rendered with a
// visible DEMO DATA label. Timestamps are real chain time, never backdated.
func SeedDemo(cur realm) string {
	caller := requireUserCallNoCoins(cur)
	if caller != deployer {
		panic("jejakpanen: only the realm deployer may seed demo data")
	}
	if demoSeeded {
		return "already-seeded:" + strings.Join(demoCodes(), ",")
	}
	if len(codes)+len(demoBatches) > maxBatches {
		panic("jejakpanen: batch cap reached; cannot seed demo batches")
	}
	actors := demoActors(cur)
	for _, d := range demoBatches {
		if _, exists := batches[d.code]; exists {
			continue // unreachable while DEMO- is reserved, but stay idempotent
		}
		b := newBatch(d.code, d.name, d.region, d.variety, d.harvestDate, d.weightKg,
			demoDocHash(d.code, "batch-document"), deployer, actors, true, cur.Address())
		for stage := 0; stage < stageCount; stage++ {
			appendAttestation(b, d.locations[stage], d.notes[stage],
				demoDocHash(d.code, stageNames[stage]))
		}
	}
	demoSeeded = true
	chain.Emit("DemoSeeded", "codes", strings.Join(demoCodes(), ","))
	return "seeded:" + strings.Join(demoCodes(), ",")
}

// ---------------------------------------------------------------------------
// Read functions
// ---------------------------------------------------------------------------

// BatchCount returns how many batches exist (demo included).
func BatchCount() int { return len(codes) }

// ListCodes returns all batch codes, newline-joined, in creation order.
func ListCodes() string { return strings.Join(codes, "\n") }

// Deployer returns the address that deployed this realm (the SeedDemo caller).
func Deployer() address { return deployer }

// DemoSeeded reports whether SeedDemo has run.
func DemoSeeded() bool { return demoSeeded }

// GetBatch returns a pipe-delimited machine-readable summary:
// code|name|region|variety|harvestDate|weightKg|docHash|organizer|
// farmer|cooperative|processor|roaster|status|custody|nextStage|
// headHash|createdAt|createdHeight|recalled|recallReason|demo
// User strings can never contain '|' (rejected at input), so fields split
// cleanly. Panics if the code is unknown.
func GetBatch(code string) string {
	b := mustBatch(code)
	parts := []string{
		b.Code, b.Name, b.Region, b.Variety, b.HarvestDate,
		strconv.FormatInt(b.WeightKg, 10), b.DocHash, b.Organizer.String(),
		b.Actors[0].String(), b.Actors[1].String(), b.Actors[2].String(), b.Actors[3].String(),
		statusOf(b), custodyOf(b).String(), strconv.Itoa(b.NextStage),
		b.HeadHash, strconv.FormatInt(b.CreatedAt, 10), strconv.FormatInt(b.CreatedHeight, 10),
		strconv.FormatBool(b.Recalled), b.RecallReason, strconv.FormatBool(b.Demo),
	}
	return strings.Join(parts, "|")
}

// GetTimeline returns one attestation per line, pipe-delimited:
// stage|stageName|actor|location|note|docHash|prevHash|hash|timestamp|height
// Empty string if no stage has attested yet. Panics if the code is unknown.
func GetTimeline(code string) string {
	b := mustBatch(code)
	lines := make([]string, 0, len(b.Attestations))
	for _, a := range b.Attestations {
		// stageNameSafe, not stageNames[a.Stage]: a tampered stage index
		// must surface as "unknown" (and fail VerifyChain), never panic
		// a read function (QC-L1).
		lines = append(lines, strings.Join([]string{
			strconv.Itoa(a.Stage), stageNameSafe(a.Stage), a.Actor.String(),
			a.Location, a.Note, a.DocHash, a.PrevHash, a.Hash,
			strconv.FormatInt(a.Timestamp, 10), strconv.FormatInt(a.Height, 10),
		}, "|"))
	}
	return strings.Join(lines, "\n")
}

// VerifyChain recomputes the genesis hash and every attestation hash from
// the stored fields and checks stage order, designated actors, prev-hash
// linkage and the head hash. The genesis hash binds every recorded batch
// field (see genesisPreimage), so tampering with name, region, variety,
// harvest date, weight or any designated actor also fails verification.
// The recall overlay, demo label and block heights are not hash-bound and
// are not covered by this check. Returns false for an unknown code.
func VerifyChain(code string) bool {
	b, ok := batches[code]
	if !ok {
		return false
	}
	_, valid := recomputeChain(b)
	return valid
}

// ---------------------------------------------------------------------------
// Hash chain
// ---------------------------------------------------------------------------

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// genesisPreimage is the exact string hashed for a batch's genesis hash.
// It binds ALL recorded batch fields (INTERFACE.md, PM revision after
// QC-M1):
//
//	sha256("jejakpanen/genesis|<code>|<name>|<region>|<variety>|
//	        <harvestDate>|<weightKg>|<organizer>|<farmer>|<cooperative>|
//	        <processor>|<roaster>|<docHash>|<createdAt>")
//
// User strings can never contain '|' or newlines (rejected at input), and
// code/date/weight/address/docHash/timestamp have fixed charsets, so the
// '|'-joined field boundaries are unambiguous. It is shown verbatim on
// the verify page so anyone can recompute it with any sha256 tool:
// printf '%s' '<preimage>' | sha256sum
func genesisPreimage(b *Batch) string {
	return genesisDomain + "|" + b.Code + "|" + b.Name + "|" + b.Region +
		"|" + b.Variety + "|" + b.HarvestDate + "|" +
		strconv.FormatInt(b.WeightKg, 10) + "|" + b.Organizer.String() +
		"|" + b.Actors[StageFarmer].String() +
		"|" + b.Actors[StageCooperative].String() +
		"|" + b.Actors[StageProcessor].String() +
		"|" + b.Actors[StageRoaster].String() +
		"|" + b.DocHash + "|" + strconv.FormatInt(b.CreatedAt, 10)
}

// attestationPreimage is the exact string hashed for an attestation.
// User strings can never contain '|' or newlines (rejected at input), so
// field boundaries in the preimage are unambiguous.
func attestationPreimage(code string, a Attestation) string {
	return a.PrevHash + "|" + code + "|" + strconv.Itoa(a.Stage) + "|" +
		a.Actor.String() + "|" + a.Location + "|" + a.Note + "|" + a.DocHash +
		"|" + strconv.FormatInt(a.Timestamp, 10)
}

// chainStep is one recomputed link, for the verify page.
type chainStep struct {
	label      string
	preimage   string
	stored     string
	recomputed string
	match      bool
}

// recomputeChain rebuilds every hash from stored fields. It returns the
// per-step detail and whether the whole chain is intact: genesis, stage
// order 0..n-1, designated actor per stage, prev-hash linkage, each hash,
// NextStage consistency, and the final head hash.
func recomputeChain(b *Batch) ([]chainStep, bool) {
	steps := make([]chainStep, 0, len(b.Attestations)+1)
	valid := true

	genesis := sha256Hex(genesisPreimage(b))
	// The stored genesis is the first attestation's PrevHash, or the head
	// hash when no stage has attested yet.
	storedGenesis := b.HeadHash
	if len(b.Attestations) > 0 {
		storedGenesis = b.Attestations[0].PrevHash
	}
	gMatch := genesis == storedGenesis
	valid = valid && gMatch
	steps = append(steps, chainStep{"genesis", genesisPreimage(b), storedGenesis, genesis, gMatch})

	prev := genesis
	for i, a := range b.Attestations {
		recomputed := sha256Hex(attestationPreimage(b.Code, a))
		match := recomputed == a.Hash && a.PrevHash == prev &&
			a.Stage == i && i < stageCount && a.Actor == b.Actors[i]
		valid = valid && match
		steps = append(steps, chainStep{
			"stage " + strconv.Itoa(a.Stage) + " " + stageNameSafe(a.Stage),
			attestationPreimage(b.Code, a), a.Hash, recomputed, match,
		})
		prev = recomputed
	}
	valid = valid && b.NextStage == len(b.Attestations) && b.HeadHash == prev
	return steps, valid
}

func stageNameSafe(stage int) string {
	if stage < 0 || stage >= stageCount {
		return "unknown"
	}
	return stageNames[stage]
}

// designatedActorSafe is stageNameSafe for the designated-actor lookup:
// an out-of-range (tampered) stage index yields a labelled placeholder
// instead of an index panic in Render (QC-L1). The verdict for such a
// batch is MISMATCH via recomputeChain; rendering must survive to say so.
func designatedActorSafe(b *Batch, stage int) string {
	if stage < 0 || stage >= stageCount {
		return "unknown (invalid stage)"
	}
	return b.Actors[stage].String()
}

// ---------------------------------------------------------------------------
// Batch construction and attestation append (shared by mutators and SeedDemo)
// ---------------------------------------------------------------------------

func newBatch(code, name, region, variety, harvestDate string, weightKg int64, docHash string, organizer address, actors [stageCount]address, demo bool, realmAddr address) *Batch {
	// time.Now() inside a realm is chain (block) time: every validator
	// executing this transaction sees the same value, so the future-date
	// check and CreatedAt below are deterministic, not wall-clock reads.
	now := time.Now().Unix()
	validateCode(code, demo)
	requireText("name", name, maxNameLen)
	requireText("region", region, maxRegionLen)
	requireText("variety", variety, maxVarietyLen)
	validateHarvestDate(harvestDate, now)
	if weightKg < minWeightKg || weightKg > maxWeightKg {
		panic("jejakpanen: weightKg must be between 1 and 100000")
	}
	validateDocHash(docHash)
	validateActors(actors, realmAddr)
	if _, exists := batches[code]; exists {
		panic("jejakpanen: batch code " + code + " already exists")
	}
	if len(codes) >= maxBatches {
		panic("jejakpanen: batch cap of 500 reached")
	}
	b := &Batch{
		Code:          code,
		Name:          name,
		Region:        region,
		Variety:       variety,
		HarvestDate:   harvestDate,
		WeightKg:      weightKg,
		DocHash:       docHash,
		Organizer:     organizer,
		Actors:        actors,
		CreatedAt:     now,
		CreatedHeight: runtime.ChainHeight(),
		Demo:          demo,
	}
	b.HeadHash = sha256Hex(genesisPreimage(b))
	batches[code] = b
	codes = append(codes, code)
	return b
}

// appendAttestation validates stage text and extends the hash chain.
// Callers are responsible for authorization (Attest) or bootstrap
// privilege (SeedDemo); the actor recorded is always the designated
// actor for the stage, never an arbitrary caller.
func appendAttestation(b *Batch, location, note, docHash string) Attestation {
	requireText("location", location, maxLocationLen)
	requireNote(note)
	validateDocHash(docHash)
	stage := b.NextStage
	a := Attestation{
		Stage:     stage,
		Actor:     b.Actors[stage],
		Location:  location,
		Note:      note,
		DocHash:   docHash,
		PrevHash:  b.HeadHash,
		Timestamp: time.Now().Unix(),
		Height:    runtime.ChainHeight(),
	}
	a.Hash = sha256Hex(attestationPreimage(b.Code, a))
	b.Attestations = append(b.Attestations, a)
	b.HeadHash = a.Hash
	b.NextStage++
	return a
}

// statusOf derives the public status from progress; recalled overlays all.
func statusOf(b *Batch) string {
	if b.Recalled {
		return "recalled"
	}
	switch b.NextStage {
	case 0:
		return "awaiting_farmer"
	case 1:
		return "registered"
	case 2:
		return "in_transit"
	case 3:
		return "processing"
	default:
		return "verified"
	}
}

// custodyOf is the next expected signer, or the roaster once verified.
func custodyOf(b *Batch) address {
	if b.NextStage >= stageCount {
		return b.Actors[StageRoaster]
	}
	return b.Actors[b.NextStage]
}

func mustBatch(code string) *Batch {
	b, ok := batches[code]
	if !ok {
		panic("jejakpanen: unknown batch code " + code)
	}
	return b
}

// ---------------------------------------------------------------------------
// Caller and input validation
// ---------------------------------------------------------------------------

// requireUserCallNoCoins enforces the mutator contract: a direct user call
// (never another realm, never MsgRun) with no coins attached. IsUserCall
// plus the OriginSend check is the pairing chain/runtime/unsafe documents
// for safe use of the tx coin envelope: a direct EOA call has no
// intermediate realm that could consume the envelope after the check.
func requireUserCallNoCoins(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("jejakpanen: mutators accept direct user calls only")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("jejakpanen: attached coins are rejected; this realm holds no funds")
	}
	return cur.Previous().Address()
}

func validateCode(code string, demo bool) {
	if len(code) < minCodeLen || len(code) > maxCodeLen {
		panic("jejakpanen: code must be 4-24 characters")
	}
	for i := 0; i < len(code); i++ {
		c := code[i]
		if !(c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-') {
			panic("jejakpanen: code may only contain A-Z, 0-9 and '-'")
		}
	}
	if code[0] == '-' || code[len(code)-1] == '-' {
		panic("jejakpanen: code may not start or end with '-'")
	}
	if strings.HasPrefix(code, demoPrefix) && !demo {
		panic("jejakpanen: DEMO- prefix is reserved for demo data")
	}
	if demo && !strings.HasPrefix(code, demoPrefix) {
		panic("jejakpanen: demo batches must use the DEMO- prefix")
	}
}

// requireText checks a required user string: non-empty after trimming,
// within cap, and free of '|' and control characters. '|' and newlines are
// rejected because they would make hash preimages ambiguous and break the
// pipe-delimited read formats.
func requireText(field, s string, maxLen int) {
	if len(s) > maxLen {
		panic("jejakpanen: " + field + " exceeds " + strconv.Itoa(maxLen) + " characters")
	}
	if strings.TrimSpace(s) == "" {
		panic("jejakpanen: " + field + " is required")
	}
	requireClean(field, s)
}

// requireNote is requireText for the optional attestation note.
func requireNote(s string) {
	if len(s) > maxNoteLen {
		panic("jejakpanen: note exceeds 280 characters")
	}
	requireClean("note", s)
}

func requireClean(field, s string) {
	for i := 0; i < len(s); i++ {
		if s[i] == '|' || s[i] < 0x20 || s[i] == 0x7f {
			panic("jejakpanen: " + field + " may not contain '|' or control characters")
		}
	}
	// Bidi-override / zero-width characters are rejected at input, not just
	// stripped at render: the verify page prints hash preimages byte-exact,
	// so a spoofing character must never enter stored state (R1).
	if markdown.StripBidiAndZeroWidth(s) != s {
		panic("jejakpanen: " + field + " may not contain bidi or zero-width characters")
	}
}

func validateDocHash(s string) {
	if len(s) != 64 {
		panic("jejakpanen: docHash must be exactly 64 lowercase hex characters")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("jejakpanen: docHash must be exactly 64 lowercase hex characters")
		}
	}
}

// validateActors enforces that every designated signer can actually sign
// its stage (QC-M2). address.IsValid() is full bech32 checksum validation
// — a shape check alone accepted the zero address and typo'd checksums,
// either of which freezes the batch forever at a stage nobody holds a key
// for, with the code held hostage. This realm's own address is rejected
// for the same reason: a realm cannot make the direct user call Attest
// requires. (SeedDemo's derived sub-addresses pass: they are valid
// checksum addresses, distinct from the realm address itself.)
func validateActors(actors [stageCount]address, realmAddr address) {
	for i := 0; i < stageCount; i++ {
		a := actors[i]
		if a == "" {
			panic("jejakpanen: " + stageNames[i] + " actor address is required")
		}
		if a.String() == zeroAddress {
			panic("jejakpanen: " + stageNames[i] +
				" actor address is the zero address; nobody can attest that stage")
		}
		if !a.IsValid() {
			panic("jejakpanen: " + stageNames[i] +
				" actor address is not a valid g1 bech32 address (checksum check failed)")
		}
		if realmAddr != "" && a == realmAddr {
			panic("jejakpanen: " + stageNames[i] +
				" actor address is this realm's own address; a realm cannot attest")
		}
		for j := i + 1; j < stageCount; j++ {
			if actors[i] == actors[j] {
				panic("jejakpanen: actor addresses must be distinct (" +
					stageNames[i] + " and " + stageNames[j] + " are the same)")
			}
		}
	}
}

// validateHarvestDate checks YYYY-MM-DD shape, that it is a real calendar
// date (including leap years, year 1990-2100), and that it is not in the
// future (QC-M3): a harvest claimed after today is not provenance, it is
// fiction. nowUnix is chain (block) time captured by the caller — the
// same value every validator sees for this transaction, so the check is
// deterministic. One day of tolerance past the current UTC date is
// allowed because Indonesia (UTC+7..+9) is already into its next calendar
// day while UTC is not: a batch harvested "today" in Aceh in the early
// morning can legitimately carry tomorrow's UTC date. Anything beyond
// UTC today + 1 day is rejected.
func validateHarvestDate(s string, nowUnix int64) {
	bad := func() { panic("jejakpanen: harvestDate must be a valid YYYY-MM-DD date") }
	if len(s) != 10 || s[4] != '-' || s[7] != '-' {
		bad()
	}
	year := atoiDigits(s[0:4], bad)
	month := atoiDigits(s[5:7], bad)
	day := atoiDigits(s[8:10], bad)
	if year < 1990 || year > 2100 || month < 1 || month > 12 || day < 1 {
		bad()
	}
	daysInMonth := [12]int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	maxDay := daysInMonth[month-1]
	if month == 2 && year%4 == 0 && (year%100 != 0 || year%400 == 0) {
		maxDay = 29
	}
	if day > maxDay {
		bad()
	}
	harvestDay := time.Date(year, time.Month(month), day, 0, 0, 0, 0, time.UTC).Unix()
	todayUTC := nowUnix - nowUnix%86400 // UTC midnight of the chain date
	if harvestDay > todayUTC+86400 {
		panic("jejakpanen: harvestDate may not be in the future")
	}
}

func atoiDigits(s string, bad func()) int {
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			bad()
		}
		n = n*10 + int(s[i]-'0')
	}
	return n
}

// ---------------------------------------------------------------------------
// Demo data (verbatim from docs/seed-story.md; change there first)
// ---------------------------------------------------------------------------

type demoBatch struct {
	code, name, region, variety, harvestDate string
	weightKg                                 int64
	locations                                [stageCount]string
	notes                                    [stageCount]string
}

var demoBatches = []demoBatch{
	{
		code: "DEMO-GAYO-01", name: "Gayo Highlands Wet-Hulled Lot (Demo)",
		region: "Takengon, Central Aceh, Sumatra", variety: "Arabica Gayo 1",
		harvestDate: "2026-10-18", weightKg: 420,
		locations: [stageCount]string{
			"Demo farm, Takengon, Central Aceh",
			"Demo cooperative collection point, Takengon",
			"Demo wet mill, Takengon",
			"Demo roastery, Jakarta",
		},
		notes: [stageCount]string{
			"Demo timeline 2026-10-18: ripe red cherries hand-picked at about 1,450 m and delivered to the cooperative the same day. [DEMO DATA]",
			"Demo timeline 2026-10-19: 420 kg received, sorted and weighed at the collection point; lot sealed and tagged DEMO-GAYO-01. [DEMO DATA]",
			"Demo timeline 2026-10-24: wet-hulled (giling basah) and dried to about 12% moisture; green coffee bagged in sealed sacks. [DEMO DATA]",
			"Demo timeline 2026-11-12: sealed sacks received and checked against the batch code; first roast profile logged. Chain complete. [DEMO DATA]",
		},
	},
	{
		code: "DEMO-TORAJA-01", name: "Toraja Sapan Washed Lot (Demo)",
		region: "Sapan, Tana Toraja, South Sulawesi", variety: "Arabica S795",
		harvestDate: "2026-09-27", weightKg: 310,
		locations: [stageCount]string{
			"Demo farm, Sapan, Tana Toraja",
			"Demo cooperative collection point, Sapan",
			"Demo washing station, Sapan",
			"Demo roastery, Makassar",
		},
		notes: [stageCount]string{
			"Demo timeline 2026-09-27: cherries hand-picked at about 1,300 m and carried down to the cooperative collection point. [DEMO DATA]",
			"Demo timeline 2026-09-28: 310 kg received, floated and sorted; only dense, ripe cherries kept for the washed lot. [DEMO DATA]",
			"Demo timeline 2026-10-05: fully washed, fermented overnight and dried on raised beds to about 11% moisture. [DEMO DATA]",
			"Demo timeline 2026-10-28: sealed sacks received in Makassar and checked against the batch code; sample roast logged. [DEMO DATA]",
		},
	},
	{
		code: "DEMO-BALI-01", name: "Kintamani Citrus Washed Lot (Demo)",
		region: "Kintamani, Bangli, Bali", variety: "Arabica Kintamani",
		harvestDate: "2026-08-16", weightKg: 260,
		locations: [stageCount]string{
			"Demo farm, Kintamani, Bangli, Bali",
			"Demo subak abian collection point, Kintamani",
			"Demo washing station, Kintamani",
			"Demo roastery, Denpasar",
		},
		notes: [stageCount]string{
			"Demo timeline 2026-08-16: cherries hand-picked at about 1,250 m among citrus trees and delivered to the subak abian. [DEMO DATA]",
			"Demo timeline 2026-08-17: 260 kg received and sorted by the subak abian demo group; lot tagged DEMO-BALI-01. [DEMO DATA]",
			"Demo timeline 2026-08-24: wet-processed and sun-dried on raised beds; green coffee sealed for the trip to Denpasar. [DEMO DATA]",
			"Demo timeline 2026-09-15: sealed sacks received in Denpasar and checked against the batch code; first roast logged. [DEMO DATA]",
		},
	},
}

func demoCodes() []string {
	out := make([]string, 0, len(demoBatches))
	for _, d := range demoBatches {
		out = append(out, d.code)
	}
	return out
}

// demoDocHash is the deterministic demo document hash from seed-story.md:
// sha256("jejakpanen/demo/<CODE>/<stage>"), stage in batch-document,
// farmer, cooperative, processor, roaster. Anyone can recompute it.
func demoDocHash(code, stage string) string {
	return sha256Hex(demoDocDomain + "/" + code + "/" + stage)
}

// demoActors derives the four fictional demo signer addresses as
// sub-addresses of this realm. They are unowned (no key exists), distinct,
// and identical for every demo batch; deriving from cur.PkgPath() keeps
// the code independent of the final deploy namespace.
func demoActors(cur realm) [stageCount]address {
	var actors [stageCount]address
	for i := 0; i < stageCount; i++ {
		actors[i] = chain.DerivePkgSubAddr(cur.PkgPath(), "demo-"+stageNames[i])
	}
	return actors
}

// ---------------------------------------------------------------------------
// Render (gnoweb markdown; all user strings escaped)
// ---------------------------------------------------------------------------

// Render serves the public pages: "" home, "batch/<CODE>" the full trail,
// "verify/<CODE>" the step-by-step hash recomputation. Unknown codes and
// paths render a friendly not-found page instead of panicking, so a
// mistyped code on a coffee bag still lands somewhere helpful.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "batch/"):
		return renderBatch(strings.TrimPrefix(path, "batch/"))
	case strings.HasPrefix(path, "verify/"):
		return renderVerify(strings.TrimPrefix(path, "verify/"))
	default:
		return "# JejakPanen\n\nUnknown page `" + esc(path) + "`.\n\n" +
			"Pages: home (no path), `batch/<CODE>`, `verify/<CODE>`.\n"
	}
}

func esc(s string) string { return markdown.EscapeInline(s) }

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# JejakPanen — Jejak Panen Kopi Indonesia\n\n")
	sb.WriteString("Indonesian coffee provenance on Gno.land. Every batch is attested in strict " +
		"order by its designated **farmer (petani) → cooperative (koperasi) → processor → " +
		"roaster**, each attestation hash-chained (sha256) to the one before it. " +
		"Rewriting any hash-bound field breaks the chain — and anyone with the batch code can check " +
		"the whole trail here, no account and no wallet needed.\n\n")
	sb.WriteString("## How to verify a batch\n\n")
	sb.WriteString("1. Find the batch code on the bag (for example `DEMO-GAYO-01`).\n")
	sb.WriteString("2. Open `batch/<CODE>` for the full trail: who claimed what, where, and when.\n")
	sb.WriteString("3. Open `verify/<CODE>` to see every hash recomputed step by step, " +
		"with the exact preimage strings you can re-hash yourself.\n\n")
	sb.WriteString("JejakPanen records claims, it does not hold money: there is no escrow, " +
		"no edit, and no delete. A recall by the organizer is permanent and stays visible.\n\n")

	sb.WriteString("## Batches (" + strconv.Itoa(len(codes)) + ")\n\n")
	if len(codes) == 0 {
		sb.WriteString("No batches yet.\n")
		return sb.String()
	}
	shown := codes
	if len(shown) > homeListCap {
		shown = shown[len(shown)-homeListCap:]
		sb.WriteString("Showing the latest " + strconv.Itoa(homeListCap) + " of " +
			strconv.Itoa(len(codes)) + " batches.\n\n")
	}
	sb.WriteString("| Code | Name | Region | Status | Trail |\n|---|---|---|---|---|\n")
	for _, code := range shown {
		b := batches[code]
		sb.WriteString("| [" + b.Code + "](:batch/" + b.Code + ") | " + esc(b.Name) +
			" | " + esc(b.Region) + " | " + statusOf(b) + demoTag(b) +
			" | " + strconv.Itoa(len(b.Attestations)) + "/4 attested · [verify](:verify/" +
			b.Code + ") |\n")
	}
	sb.WriteString("\nCodes starting with `DEMO-` are demo data, seeded once by the deployer; " +
		"real batches can never use that prefix.\n")
	return sb.String()
}

func demoTag(b *Batch) string {
	if b.Demo {
		return " · **DEMO DATA**"
	}
	return ""
}

func renderBatch(code string) string {
	b, ok := batches[code]
	if !ok {
		return notFound(code)
	}
	var sb strings.Builder
	sb.WriteString("# " + esc(b.Name) + "\n\n")
	if b.Demo {
		sb.WriteString("> **DEMO DATA** — fictional batch seeded for demonstration. " +
			"Not real coffee, not a real partner.\n\n")
	}
	if b.Recalled {
		sb.WriteString("> **RECALLED** by the organizer at " + formatTime(b.RecalledAt) +
			": " + esc(b.RecallReason) + "\n\n")
	}
	sb.WriteString("| Field | Value |\n|---|---|\n")
	row := func(k, v string) { sb.WriteString("| " + k + " | " + v + " |\n") }
	row("Batch code", "`"+b.Code+"`")
	row("Status", "**"+statusOf(b)+"**")
	row("Region", esc(b.Region))
	row("Variety", esc(b.Variety))
	row("Harvest date", b.HarvestDate)
	row("Weight", strconv.FormatInt(b.WeightKg, 10)+" kg")
	row("Organizer", "`"+b.Organizer.String()+"`")
	row("Custody (next signer)", "`"+custodyOf(b).String()+"`")
	row("Batch document hash (sha256)", "`"+b.DocHash+"`")
	row("Registered", formatTime(b.CreatedAt)+" (height "+strconv.FormatInt(b.CreatedHeight, 10)+")")
	row("Head hash", "`"+b.HeadHash+"`")
	sb.WriteString("\n[Verify this chain step by step](:verify/" + b.Code + ")\n")

	sb.WriteString("\n## Trail\n\n")
	for stage := 0; stage < stageCount; stage++ {
		sb.WriteString("### " + stageProgressMark(b, stage) + " " + stageLabels[stage] + "\n\n")
		sb.WriteString("Designated actor: `" + b.Actors[stage].String() + "`\n\n")
		if stage < len(b.Attestations) {
			a := b.Attestations[stage]
			sb.WriteString("- Location: " + esc(a.Location) + "\n")
			if a.Note != "" {
				sb.WriteString("- Note: " + esc(a.Note) + "\n")
			}
			sb.WriteString("- Attested: " + formatTime(a.Timestamp) +
				" (height " + strconv.FormatInt(a.Height, 10) + ")\n")
			sb.WriteString("- Document hash: `" + a.DocHash + "`\n")
			sb.WriteString("- Attestation hash: `" + a.Hash + "`\n\n")
		} else if b.Recalled {
			sb.WriteString("Not attested — batch recalled before this stage.\n\n")
		} else if stage == b.NextStage {
			sb.WriteString("Awaiting attestation by the designated actor above.\n\n")
		} else {
			sb.WriteString("Pending earlier stages.\n\n")
		}
	}
	if b.NextStage >= stageCount && !b.Recalled {
		sb.WriteString("**Roasted and verified** — all four stages attested in order; " +
			"the chain is complete.\n")
	}
	return sb.String()
}

func stageProgressMark(b *Batch, stage int) string {
	if stage < len(b.Attestations) {
		return "[x]"
	}
	return "[ ]"
}

// renderVerify is the judge-friendly page: every hash recomputed from the
// stored fields, shown next to the stored hash with MATCH/MISMATCH, plus
// the exact preimage so the recomputation can be repeated off-chain.
func renderVerify(code string) string {
	b, ok := batches[code]
	if !ok {
		return notFound(code)
	}
	steps, valid := recomputeChain(b)
	var sb strings.Builder
	sb.WriteString("# Verify " + b.Code + " — " + esc(b.Name) + "\n\n")
	if b.Demo {
		sb.WriteString("> **DEMO DATA** — fictional batch; the verification math is real.\n\n")
	}
	if valid {
		sb.WriteString("## Chain verdict: MATCH\n\n" +
			"Every hash below was recomputed from the stored fields and matches. " +
			"The genesis hash binds the batch code, name, region, variety, harvest " +
			"date, weight, organizer, all four designated actors, document hash and " +
			"creation time, and each attestation hash binds its stage, actor, " +
			"location, note, document hash and timestamp — none of those hash-bound " +
			"fields has been altered since it was recorded. (The recall overlay, " +
			"demo label and block heights are recorded but not hash-bound.)\n\n")
	} else {
		sb.WriteString("## Chain verdict: MISMATCH\n\n" +
			"At least one recomputed hash differs from the stored hash. " +
			"Treat this batch's trail as tampered or inconsistent.\n\n")
	}
	if b.Recalled {
		sb.WriteString("This batch is **RECALLED**: " + esc(b.RecallReason) +
			" (recall does not change the hash chain; history stays verifiable).\n\n")
	}
	sb.WriteString("Status: **" + statusOf(b) + "** · " +
		strconv.Itoa(len(b.Attestations)) + "/4 stages attested · head hash `" +
		b.HeadHash + "`\n\n")
	sb.WriteString("How to recompute yourself: each step hashes the exact preimage string " +
		"shown, with sha256, hex-encoded. For example, save a preimage without a trailing " +
		"newline and run `sha256sum` on it; the digest must equal the recomputed hash.\n\n")

	for i, step := range steps {
		verdict := "MATCH"
		if !step.match {
			verdict = "MISMATCH"
		}
		sb.WriteString("## Step " + strconv.Itoa(i) + " — " + step.label + ": " + verdict + "\n\n")
		if i > 0 {
			a := b.Attestations[i-1]
			sb.WriteString("- Actor: `" + a.Actor.String() + "` (designated: `" +
				designatedActorSafe(b, a.Stage) + "`)\n")
			sb.WriteString("- Location: " + esc(a.Location) + "\n")
			sb.WriteString("- Attested: " + formatTime(a.Timestamp) +
				" (height " + strconv.FormatInt(a.Height, 10) + ")\n")
			sb.WriteString("- Previous hash: `" + a.PrevHash + "`\n")
		} else {
			// Genesis binds every recorded batch field; list them so the
			// preimage below can be checked field by field (QC-M1).
			sb.WriteString("- Name: " + esc(b.Name) + "\n")
			sb.WriteString("- Region: " + esc(b.Region) + "\n")
			sb.WriteString("- Variety: " + esc(b.Variety) + "\n")
			sb.WriteString("- Harvest date: " + b.HarvestDate + "\n")
			sb.WriteString("- Weight: " + strconv.FormatInt(b.WeightKg, 10) + " kg\n")
			sb.WriteString("- Organizer: `" + b.Organizer.String() + "`\n")
			for stage := 0; stage < stageCount; stage++ {
				sb.WriteString("- Designated " + stageNames[stage] + ": `" +
					b.Actors[stage].String() + "`\n")
			}
			sb.WriteString("- Batch document hash: `" + b.DocHash + "`\n")
			sb.WriteString("- Registered: " + formatTime(b.CreatedAt) +
				" (height " + strconv.FormatInt(b.CreatedHeight, 10) + ")\n")
		}
		sb.WriteString("- Stored hash: `" + step.stored + "`\n")
		sb.WriteString("- Recomputed hash: `" + step.recomputed + "`\n")
		sb.WriteString("- Result: **" + verdict + "**\n\n")
		fence := markdown.CodeFence(step.preimage, 3)
		sb.WriteString("Preimage (exact bytes hashed):\n\n" + fence + "\n" + step.preimage + "\n" + fence + "\n\n")
	}
	sb.WriteString("[Back to the batch trail](:batch/" + b.Code + ")\n")
	return sb.String()
}

func notFound(code string) string {
	return "# JejakPanen\n\nNo batch with code `" + esc(code) + "` exists. " +
		"Check the code on the bag — codes are uppercase letters, digits and '-' " +
		"(for example `DEMO-GAYO-01`).\n"
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}
