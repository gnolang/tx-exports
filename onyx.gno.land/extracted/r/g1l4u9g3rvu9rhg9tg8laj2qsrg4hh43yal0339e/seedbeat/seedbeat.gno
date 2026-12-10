// Package pattern implements the stateful Seedbeat Studio realm on Gno.land:
// minting deterministic emblem SVG + synth patches, folding parent pairs
// into child lineages, and routing GNOT tips across parent creators.
package seedbeat

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxTitleLen = 48
	MaxPageSize = 50
)

// Record stores an on-chain Pattern patch and its lineage metadata.
type Record struct {
	ID         uint64
	Title      string
	Creator    address
	ParentA    uint64
	ParentB    uint64
	Generation uint32
	CreatedAt  int64
	TipsUgnot  int64
	RemixCount  uint32
	Patch      seedbeat.Patch
}

var (
	records    *avl.Tree // zero-padded id -> *Record
	nextID     uint64
	totalRemixes uint64
	totalTips  int64
)

func init(cur realm) {
	records = avl.NewTree()
	creator := cur.Previous().Address()
	if creator == "" {
		creator = cur.Address()
	}
	seedGenesis(creator)
}

func seedGenesis(creator address) {
	starters := []struct {
		title string
		patch seedbeat.Patch
	}{
		{
			title: "First Light",
			patch: seedbeat.Patch{
				Symmetry:    6,
				Palette:     0, // Ivory
				Scale:       0, // Minor
				Wave:        0, // Pluck
				BPM:         96,
				Layers: 4,
				Twist:   12,
				LeadMask:    0x9249,
				BassMask:    0x1011,
				Seed:        0x534545440001,
			},
		},
		{
			title: "Night Pulse",
			patch: seedbeat.Patch{
				Symmetry:    8,
				Palette:     1, // Charcoal
				Scale:       1, // Phrygian
				Wave:        1, // Warm Sine
				BPM:         114,
				Layers: 4,
				Twist:   -18,
				LeadMask:    0xA55A,
				BassMask:    0x8889,
				Seed:        0x534545440002,
			},
		},
		{
			title: "Golden Hour",
			patch: seedbeat.Patch{
				Symmetry:    4,
				Palette:     4, // Ochre
				Scale:       2, // Yo
				Wave:        3, // Bell
				BPM:         84,
				Layers: 5,
				Twist:   24,
				LeadMask:    0x8421,
				BassMask:    0x4041,
				Seed:        0x534545440003,
			},
		},
	}

	for _, s := range starters {
		insertRecord(s.title, creator, 0, 0, 1, s.patch)
	}
}

// MintPatch mints an original Generation-1 Pattern with explicit genome parameters.
func MintPatch(
	cur realm,
	title string,
	symmetry uint8,
	palette uint8,
	scale uint8,
	wave uint8,
	bpm uint16,
	layers uint8,
	twist int16,
	leadMask uint16,
	bassMask uint16,
	seed uint64,
) uint64 {
	cleanTitle := sanitizeTitle(title)
	creator := callerAddress(cur)
	patch := seedbeat.Patch{
		Symmetry:    symmetry,
		Palette:     palette,
		Scale:       scale,
		Wave:        wave,
		BPM:         bpm,
		Layers: layers,
		Twist:   twist,
		LeadMask:    leadMask,
		BassMask:    bassMask,
		Seed:        seed,
	}
	if err := patch.Validate(); err != nil {
		panic(err.Error())
	}

	rec := insertRecord(cleanTitle, creator, 0, 0, 1, patch)
	chain.Emit("PatternMinted",
		"id", strconv.FormatUint(rec.ID, 10),
		"creator", creator.String(),
		"title", rec.Title,
	)
	return rec.ID
}

// MintRandom mints a Generation-1 Pattern derived deterministically from salt and chain height.
func MintRandom(cur realm, title string, salt uint64) uint64 {
	cleanTitle := sanitizeTitle(title)
	creator := callerAddress(cur)
	entropy := salt ^ (uint64(runtime.ChainHeight()) << 16) ^ (nextID + 1)
	patch := seedbeat.FromSeed(entropy)
	rec := insertRecord(cleanTitle, creator, 0, 0, 1, patch)
	chain.Emit("PatternMinted",
		"id", strconv.FormatUint(rec.ID, 10),
		"creator", creator.String(),
		"title", rec.Title,
	)
	return rec.ID
}

// RemixPatterns remixes two existing Patterns into a new child Pattern inheriting traits from both.
// Any ugnot sent with the call is split 50/50 between the two parent creators.
func RemixPatterns(cur realm, idA, idB uint64, title string, salt uint64) uint64 {
	if idA == idB {
		panic("seedbeat: cannot fold a Pattern with itself")
	}
	parentA := mustGetRecord(idA)
	parentB := mustGetRecord(idB)
	cleanTitle := sanitizeTitle(title)
	creator := callerAddress(cur)

	gen := parentA.Generation
	if parentB.Generation > gen {
		gen = parentB.Generation
	}
	gen++

	// The caller's salt is the complete remix input, so browser previews match
	// the committed child even when chain height changes before submission.
	childPatch := seedbeat.Remix(parentA.Patch, parentB.Patch, salt)

	parentA.RemixCount++
	parentB.RemixCount++
	totalRemixes++

	rec := insertRecord(cleanTitle, creator, idA, idB, gen, childPatch)

	// Distribute any optional ugnot tribute 50/50 to parent creators.
	if cur.Previous().IsUserCall() {
		sent := unsafe.OriginSend().AmountOf("ugnot")
		if sent > 0 {
			b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
			realmAddr := cur.Address()
			halfB := sent / 2
			halfA := sent - halfB
			if halfA > 0 {
				b.SendCoins(realmAddr, parentA.Creator, chain.NewCoins(chain.NewCoin("ugnot", halfA)))
				parentA.TipsUgnot += halfA
			}
			if halfB > 0 {
				b.SendCoins(realmAddr, parentB.Creator, chain.NewCoins(chain.NewCoin("ugnot", halfB)))
				parentB.TipsUgnot += halfB
			}
			totalTips += sent
		}
	}

	chain.Emit("PatternRemixed",
		"id", strconv.FormatUint(rec.ID, 10),
		"parentA", strconv.FormatUint(idA, 10),
		"parentB", strconv.FormatUint(idB, 10),
		"creator", creator.String(),
	)
	return rec.ID
}

// TipPattern sends attached ugnot to a Pattern's creator.
// For folded Patterns (Gen > 1), 70% goes to the creator and 15% each to ParentA and ParentB creators.
func TipPattern(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("seedbeat: TipPattern must be a direct user call")
	}
	rec := mustGetRecord(id)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("seedbeat: attach positive ugnot amount to tip")
	}

	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	realmAddr := cur.Address()

	if rec.ParentA == 0 || rec.ParentB == 0 {
		b.SendCoins(realmAddr, rec.Creator, chain.NewCoins(chain.NewCoin("ugnot", sent)))
	} else {
		parentA := mustGetRecord(rec.ParentA)
		parentB := mustGetRecord(rec.ParentB)
		shareA := (sent * 15) / 100
		shareB := (sent * 15) / 100
		shareCreator := sent - shareA - shareB
		if shareCreator > 0 {
			b.SendCoins(realmAddr, rec.Creator, chain.NewCoins(chain.NewCoin("ugnot", shareCreator)))
		}
		if shareA > 0 {
			b.SendCoins(realmAddr, parentA.Creator, chain.NewCoins(chain.NewCoin("ugnot", shareA)))
		}
		if shareB > 0 {
			b.SendCoins(realmAddr, parentB.Creator, chain.NewCoins(chain.NewCoin("ugnot", shareB)))
		}
	}

	rec.TipsUgnot += sent
	totalTips += sent

	chain.Emit("PatternTipped",
		"id", strconv.FormatUint(id, 10),
		"from", cur.Previous().Address().String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
}

// Count returns the total number of minted Patterns.
func Count() uint64 {
	return nextID
}

// GetPatternJSON returns a JSON object for a single Pattern by ID.
func GetPatternJSON(id uint64) string {
	rec := mustGetRecord(id)
	return recordToJSON(rec)
}

// ListPatternsJSON returns a JSON array of Patterns in reverse chronological order (newest first).
func ListPatternsJSON(offset, limit uint64) string {
	if limit == 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	var items []string
	var idx uint64
	records.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if idx < offset {
			idx++
			return false
		}
		if uint64(len(items)) >= limit {
			return true
		}
		rec := val.(*Record)
		items = append(items, recordToJSON(rec))
		idx++
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// GetStatsJSON returns aggregate studio statistics as JSON.
func GetStatsJSON() string {
	return ufmt.Sprintf(
		`{"totalPatterns":%d,"totalRemixes":%d,"totalTipsUgnot":%d}`,
		nextID, totalRemixes, totalTips,
	)
}

func insertRecord(title string, creator address, parentA, parentB uint64, gen uint32, patch seedbeat.Patch) *Record {
	nextID++
	rec := &Record{
		ID:         nextID,
		Title:      title,
		Creator:    creator,
		ParentA:    parentA,
		ParentB:    parentB,
		Generation: gen,
		CreatedAt:  runtime.ChainHeight(),
		Patch:      patch,
	}
	records.Set(padID(rec.ID), rec)
	return rec
}

func getRecord(id uint64) (*Record, bool) {
	if id == 0 {
		return nil, false
	}
	val := records.Get(padID(id))
	if val == nil {
		return nil, false
	}
	return val.(*Record), true
}

func mustGetRecord(id uint64) *Record {
	rec, ok := getRecord(id)
	if !ok {
		panic("seedbeat: record not found: " + strconv.FormatUint(id, 10))
	}
	return rec
}

func callerAddress(cur realm) address {
	addr := cur.Previous().Address()
	if addr == "" {
		panic("seedbeat: missing caller address")
	}
	return addr
}

func sanitizeTitle(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		panic("seedbeat: title cannot be empty")
	}
	if len(trimmed) > MaxTitleLen {
		panic("seedbeat: title exceeds 48 bytes")
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 32 || c == '<' || c == '>' || c == '"' || c == '\\' || c == '|' || c == '[' || c == ']' {
			panic("seedbeat: title contains disallowed characters")
		}
	}
	return trimmed
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func recordToJSON(rec *Record) string {
	p := rec.Patch
	return ufmt.Sprintf(
		`{"id":%d,"title":"%s","creator":"%s","parentA":%d,"parentB":%d,"generation":%d,"createdAt":%d,"tipsUgnot":%d,"remixCount":%d,"patch":{"symmetry":%d,"palette":%d,"scale":%d,"wave":%d,"bpm":%d,"layers":%d,"twist":%d,"leadMask":%d,"bassMask":%d,"seed":"%s"}}`,
		rec.ID,
		rec.Title,
		rec.Creator.String(),
		rec.ParentA,
		rec.ParentB,
		rec.Generation,
		rec.CreatedAt,
		rec.TipsUgnot,
		rec.RemixCount,
		p.Symmetry,
		p.Palette,
		p.Scale,
		p.Wave,
		p.BPM,
		p.Layers,
		p.Twist,
		p.LeadMask,
		p.BassMask,
		strconv.FormatUint(p.Seed, 10),
	)
}
