// Package kami implements the stateful Kami Studio realm on Gno.land:
// minting deterministic origami SVG + synth patches, folding parent pairs
// into child lineages, and routing GNOT tips across parent creators.
package kami

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/kami"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxTitleLen = 48
	MaxPageSize = 50
)

// Record stores an on-chain Kami patch and its lineage metadata.
type Record struct {
	ID         uint64
	Title      string
	Creator    address
	ParentA    uint64
	ParentB    uint64
	Generation uint32
	CreatedAt  int64
	TipsUgnot  int64
	FoldCount  uint32
	Patch      kami.Patch
}

var (
	records    *avl.Tree // zero-padded id -> *Record
	nextID     uint64
	totalFolds uint64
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
		patch kami.Patch
	}{
		{
			title: "Koto Sunrise",
			patch: kami.Patch{
				Symmetry:    6,
				Palette:     0, // Washi
				Scale:       0, // Hirajoshi
				Wave:        0, // Koto Pluck
				BPM:         96,
				CreaseDepth: 4,
				FoldTwist:   12,
				LeadMask:    0x9249,
				BassMask:    0x1011,
				Seed:        0x4B414D490001,
			},
		},
		{
			title: "Sumi Pulse",
			patch: kami.Patch{
				Symmetry:    8,
				Palette:     1, // Sumi
				Scale:       1, // Insen
				Wave:        1, // Warm Sine
				BPM:         114,
				CreaseDepth: 4,
				FoldTwist:   -18,
				LeadMask:    0xA55A,
				BassMask:    0x8889,
				Seed:        0x4B414D490002,
			},
		},
		{
			title: "Kintsugi Bloom",
			patch: kami.Patch{
				Symmetry:    4,
				Palette:     4, // Kintsugi
				Scale:       2, // Yo
				Wave:        3, // Shrine Bell
				BPM:         84,
				CreaseDepth: 5,
				FoldTwist:   24,
				LeadMask:    0x8421,
				BassMask:    0x4041,
				Seed:        0x4B414D490003,
			},
		},
	}

	for _, s := range starters {
		insertRecord(s.title, creator, 0, 0, 1, s.patch)
	}
}

// MintPatch mints an original Generation-1 Kami with explicit genome parameters.
func MintPatch(
	cur realm,
	title string,
	symmetry uint8,
	palette uint8,
	scale uint8,
	wave uint8,
	bpm uint16,
	creaseDepth uint8,
	foldTwist int16,
	leadMask uint16,
	bassMask uint16,
	seed uint64,
) uint64 {
	cleanTitle := sanitizeTitle(title)
	creator := callerAddress(cur)
	patch := kami.Patch{
		Symmetry:    symmetry,
		Palette:     palette,
		Scale:       scale,
		Wave:        wave,
		BPM:         bpm,
		CreaseDepth: creaseDepth,
		FoldTwist:   foldTwist,
		LeadMask:    leadMask,
		BassMask:    bassMask,
		Seed:        seed,
	}
	if err := patch.Validate(); err != nil {
		panic(err.Error())
	}

	rec := insertRecord(cleanTitle, creator, 0, 0, 1, patch)
	chain.Emit("KamiMinted",
		"id", strconv.FormatUint(rec.ID, 10),
		"creator", creator.String(),
		"title", rec.Title,
	)
	return rec.ID
}

// MintRandom mints a Generation-1 Kami derived deterministically from salt and chain height.
func MintRandom(cur realm, title string, salt uint64) uint64 {
	cleanTitle := sanitizeTitle(title)
	creator := callerAddress(cur)
	entropy := salt ^ (uint64(runtime.ChainHeight()) << 16) ^ (nextID + 1)
	patch := kami.FromSeed(entropy)
	rec := insertRecord(cleanTitle, creator, 0, 0, 1, patch)
	chain.Emit("KamiMinted",
		"id", strconv.FormatUint(rec.ID, 10),
		"creator", creator.String(),
		"title", rec.Title,
	)
	return rec.ID
}

// FoldKamis folds two existing Kamis into a new child Kami inheriting traits from both.
// Any ugnot sent with the call is split 50/50 between the two parent creators.
func FoldKamis(cur realm, idA, idB uint64, title string, salt uint64) uint64 {
	if idA == idB {
		panic("kami: cannot fold a Kami with itself")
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

	// The caller's salt is the complete fold input, so browser previews match
	// the committed child even when chain height changes before submission.
	childPatch := kami.Fold(parentA.Patch, parentB.Patch, salt)

	parentA.FoldCount++
	parentB.FoldCount++
	totalFolds++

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

	chain.Emit("KamiFolded",
		"id", strconv.FormatUint(rec.ID, 10),
		"parentA", strconv.FormatUint(idA, 10),
		"parentB", strconv.FormatUint(idB, 10),
		"creator", creator.String(),
	)
	return rec.ID
}

// TipKami sends attached ugnot to a Kami's creator.
// For folded Kamis (Gen > 1), 70% goes to the creator and 15% each to ParentA and ParentB creators.
func TipKami(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("kami: TipKami must be a direct user call")
	}
	rec := mustGetRecord(id)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("kami: attach positive ugnot amount to tip")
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

	chain.Emit("KamiTipped",
		"id", strconv.FormatUint(id, 10),
		"from", cur.Previous().Address().String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
}

// Count returns the total number of minted Kamis.
func Count() uint64 {
	return nextID
}

// GetKamiJSON returns a JSON object for a single Kami by ID.
func GetKamiJSON(id uint64) string {
	rec := mustGetRecord(id)
	return recordToJSON(rec)
}

// ListKamisJSON returns a JSON array of Kamis in reverse chronological order (newest first).
func ListKamisJSON(offset, limit uint64) string {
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
		`{"totalKamis":%d,"totalFolds":%d,"totalTipsUgnot":%d}`,
		nextID, totalFolds, totalTips,
	)
}

func insertRecord(title string, creator address, parentA, parentB uint64, gen uint32, patch kami.Patch) *Record {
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
		panic("kami: record not found: " + strconv.FormatUint(id, 10))
	}
	return rec
}

func callerAddress(cur realm) address {
	addr := cur.Previous().Address()
	if addr == "" {
		panic("kami: missing caller address")
	}
	return addr
}

func sanitizeTitle(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		panic("kami: title cannot be empty")
	}
	if len(trimmed) > MaxTitleLen {
		panic("kami: title exceeds 48 bytes")
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 32 || c == '<' || c == '>' || c == '"' || c == '\\' || c == '|' || c == '[' || c == ']' {
			panic("kami: title contains disallowed characters")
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
		`{"id":%d,"title":"%s","creator":"%s","parentA":%d,"parentB":%d,"generation":%d,"createdAt":%d,"tipsUgnot":%d,"foldCount":%d,"patch":{"symmetry":%d,"palette":%d,"scale":%d,"wave":%d,"bpm":%d,"creaseDepth":%d,"foldTwist":%d,"leadMask":%d,"bassMask":%d,"seed":"%s"}}`,
		rec.ID,
		rec.Title,
		rec.Creator.String(),
		rec.ParentA,
		rec.ParentB,
		rec.Generation,
		rec.CreatedAt,
		rec.TipsUgnot,
		rec.FoldCount,
		p.Symmetry,
		p.Palette,
		p.Scale,
		p.Wave,
		p.BPM,
		p.CreaseDepth,
		p.FoldTwist,
		p.LeadMask,
		p.BassMask,
		strconv.FormatUint(p.Seed, 10),
	)
}
