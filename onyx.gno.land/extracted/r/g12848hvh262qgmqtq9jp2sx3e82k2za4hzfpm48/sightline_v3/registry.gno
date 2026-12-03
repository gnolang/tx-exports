package sightline_v3

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxNameChars      = 40
	maxNoteChars      = 200
	maxPageLimit      = 100
	maxHistoryPoints  = 24
	maxNotesPerEntity = 20
	maxRecentActivity = 20
	jsonHexChars      = "0123456789abcdef"
)

var (
	// entities maps target.String() -> *Entity.
	entities = avl.NewTree()
	// votes maps (target.String() + ":" + voter.String()) -> "endorse" | "flag".
	votes = avl.NewTree()
	// analysts maps analyst.String() -> *AnalystStats.
	analysts = avl.NewTree()

	totalEndorsements int64
	totalFlags        int64
	totalNotes        int64

	recentActivity []*ActivityEvent
)

// RegisterLabel registers a new label for target, or updates an existing label
// if and only if unsafe.OriginCaller() is the original Author.
func RegisterLabel(cur realm, target address, name, category, note string) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	cleanName := strings.TrimSpace(name)
	nameChars := countRunes(cleanName)
	if nameChars < 1 || nameChars > maxNameChars {
		panic("name must be between 1 and 40 characters")
	}

	if !IsValidCategory(category) {
		panic("invalid category")
	}

	cleanNote := strings.TrimSpace(note)
	if countRunes(cleanNote) > maxNoteChars {
		panic("note must be at most 200 characters")
	}

	key := target.String()
	height := runtime.ChainHeight()

	if raw := entities.Get(key); raw != nil {
		ent := raw.(*Entity)
		if ent.Author != caller {
			panic("only the original author can update this label")
		}
		ent.Name = cleanName
		ent.Category = category
		ent.Note = cleanNote
		ent.BlockHeight = height
		recordActivity("UPDATE", target, caller, cleanName+" ("+category+")", height)
		return
	}

	ent := &Entity{
		Address:      target,
		Name:         cleanName,
		Category:     category,
		Note:         cleanNote,
		Author:       caller,
		Endorsements: 0,
		Flags:        0,
		BlockHeight:  height,
		TrustHistory: []int64{0, 0},
	}
	entities.Set(key, ent)
	recordAnalystLabel(caller)
	recordActivity("LABEL", target, caller, cleanName+" ("+category+")", height)
}

// Endorse increments a registered target entity's endorsement counter and updates its trust trend.
// Each caller may vote (endorse or flag) at most once per target address.
func Endorse(cur realm, target address) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	key := target.String()
	raw := entities.Get(key)
	if raw == nil {
		panic("target address is not registered")
	}

	voteKey := key + ":" + caller.String()
	if votes.Has(voteKey) {
		panic("caller has already voted on this address")
	}

	weight := VoteWeight(caller)
	votes.Set(voteKey, "endorse")
	ent := raw.(*Entity)
	ent.Endorsements++
	ent.WeightedEndorsements += weight
	totalEndorsements++
	recordAnalystEndorsement(ent.Author)

	score := computeTrustScore(ent)
	appendHistory(ent, score)
	recordActivity("ENDORSE", target, caller, ent.Name+" (trust "+strconv.FormatInt(score, 10)+")", runtime.ChainHeight())
}

// Flag increments a registered target entity's risk flag counter and updates its trust trend.
// Each caller may vote (endorse or flag) at most once per target address.
func Flag(cur realm, target address) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	key := target.String()
	raw := entities.Get(key)
	if raw == nil {
		panic("target address is not registered")
	}

	voteKey := key + ":" + caller.String()
	if votes.Has(voteKey) {
		panic("caller has already voted on this address")
	}

	weight := VoteWeight(caller)
	votes.Set(voteKey, "flag")
	ent := raw.(*Entity)
	ent.Flags++
	ent.WeightedFlags += weight
	totalFlags++

	score := computeTrustScore(ent)
	appendHistory(ent, score)
	recordActivity("FLAG", target, caller, ent.Name+" (trust "+strconv.FormatInt(score, 10)+")", runtime.ChainHeight())
}

// AddIntelNote attaches a community intelligence report to a registered target address.
func AddIntelNote(cur realm, target address, text string) {
	caller := unsafe.OriginCaller()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	if !target.IsValid() {
		panic("invalid target address")
	}

	cleanText := strings.TrimSpace(text)
	chars := countRunes(cleanText)
	if chars < 1 || chars > maxNoteChars {
		panic("intel note must be between 1 and 200 characters")
	}

	key := target.String()
	raw := entities.Get(key)
	if raw == nil {
		panic("target address is not registered")
	}

	height := runtime.ChainHeight()
	ent := raw.(*Entity)
	appendEntityNote(ent, caller, cleanText, height)
	recordAnalystNote(caller)
	recordActivity("NOTE", target, caller, ent.Name, height)
}

func appendEntityNote(ent *Entity, author address, text string, height int64) {
	ent.Notes = append(ent.Notes, &IntelNote{
		Author:      author,
		Text:        text,
		BlockHeight: height,
	})
	if len(ent.Notes) > maxNotesPerEntity {
		ent.Notes = ent.Notes[len(ent.Notes)-maxNotesPerEntity:]
	}
	totalNotes++
}

// --- Analyst Leaderboard Helpers ---

func getOrCreateAnalyst(addr address) *AnalystStats {
	key := addr.String()
	if raw := analysts.Get(key); raw != nil {
		return raw.(*AnalystStats)
	}
	st := &AnalystStats{Address: addr}
	analysts.Set(key, st)
	return st
}

func recordAnalystLabel(addr address) {
	getOrCreateAnalyst(addr).LabelsCreated++
}

func recordAnalystEndorsement(addr address) {
	if addr.IsValid() {
		getOrCreateAnalyst(addr).EndorsementsReceived++
	}
}

func recordAnalystNote(addr address) {
	getOrCreateAnalyst(addr).NotesSubmitted++
}

func recordAnalystBountyWin(addr address, ugnot int64) {
	st := getOrCreateAnalyst(addr)
	st.BountiesWon++
	st.UgnotEarned += ugnot
}

func sortedAnalysts() []*AnalystStats {
	var list []*AnalystStats
	analysts.Iterate("", "", func(key string, value any) bool {
		list = append(list, value.(*AnalystStats))
		return false
	})
	for i := 1; i < len(list); i++ {
		item := list[i]
		j := i - 1
		for j >= 0 && analystBefore(item, list[j]) {
			list[j+1] = list[j]
			j--
		}
		list[j+1] = item
	}
	return list
}

func analystBefore(a, b *AnalystStats) bool {
	pa := computeAnalystPoints(a)
	pb := computeAnalystPoints(b)
	if pa != pb {
		return pa > pb
	}
	if a.BountiesWon != b.BountiesWon {
		return a.BountiesWon > b.BountiesWon
	}
	return a.Address.String() < b.Address.String()
}

// --- On-Chain Composability API for Other Gno Realms ---

// IsRegistered reports whether addr has a registered label in Sightline.
func IsRegistered(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	return entities.Has(addr.String())
}

// GetCategory returns the registered category of addr, or "" if unlabeled.
func GetCategory(addr address) string {
	if !addr.IsValid() {
		return ""
	}
	raw := entities.Get(addr.String())
	if raw == nil {
		return ""
	}
	return raw.(*Entity).Category
}

// TrustScore returns the net community trust score (Endorsements - 2*Flags), or 0 if unlabeled.
func TrustScore(addr address) int64 {
	if !addr.IsValid() {
		return 0
	}
	raw := entities.Get(addr.String())
	if raw == nil {
		return 0
	}
	return computeTrustScore(raw.(*Entity))
}

// IsRisky reports whether addr is classified as high risk by category or community flags.
func IsRisky(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	raw := entities.Get(addr.String())
	if raw == nil {
		return false
	}
	status, _ := computeTrustStatus(raw.(*Entity))
	return status == "High Risk"
}

// TrustStatus returns one of "Verified", "Neutral", "Caution", "High Risk", or "Unlabeled".
func TrustStatus(addr address) string {
	if !addr.IsValid() {
		return "Unlabeled"
	}
	raw := entities.Get(addr.String())
	if raw == nil {
		return "Unlabeled"
	}
	status, _ := computeTrustStatus(raw.(*Entity))
	return status
}

// AnalystPoints returns the reputation score of addr on the Sightline leaderboard.
func AnalystPoints(addr address) int64 {
	if !addr.IsValid() {
		return 0
	}
	raw := analysts.Get(addr.String())
	if raw == nil {
		return 0
	}
	return computeAnalystPoints(raw.(*AnalystStats))
}

// VoteWeight returns the Sybil-resistant voting power (1x to 4x) of addr based on its Analyst Tier.
func VoteWeight(addr address) int64 {
	return computeVoteWeight(AnalystPoints(addr))
}

// --- JSON Query Endpoints for Wallets, Indexers & Web App ---

// GetLabelJSON returns a manually escaped JSON object for addr, or "{}" if not found.
func GetLabelJSON(addr string) string {
	key := strings.TrimSpace(addr)
	if key == "" {
		return "{}"
	}
	raw := entities.Get(key)
	if raw == nil {
		return "{}"
	}
	return encodeEntityJSON(raw.(*Entity))
}

// ListLabelsJSON returns a paginated, manually escaped JSON array of registered entities.
func ListLabelsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		return "[]"
	}
	if limit > maxPageLimit {
		limit = maxPageLimit
	}
	if offset >= entities.Size() {
		return "[]"
	}

	var b strings.Builder
	b.Grow(256)
	b.WriteByte('[')

	first := true
	entities.IterateByOffset(offset, limit, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(encodeEntityJSON(value.(*Entity)))
		return false
	})

	b.WriteByte(']')
	return b.String()
}

// ListAnalystsJSON returns top-ranked analysts as a JSON array.
func ListAnalystsJSON(limit int) string {
	if limit <= 0 {
		return "[]"
	}
	if limit > maxPageLimit {
		limit = maxPageLimit
	}
	list := sortedAnalysts()
	if len(list) > limit {
		list = list[:limit]
	}

	var b strings.Builder
	b.Grow(256)
	b.WriteByte('[')
	for i := 0; i < len(list); i++ {
		if i > 0 {
			b.WriteByte(',')
		}
		st := list[i]
		pts := computeAnalystPoints(st)
		rank, _ := computeAnalystRank(pts)
		b.WriteString(`{"address":"`)
		b.WriteString(escapeJSON(st.Address.String()))
		b.WriteString(`","points":`)
		b.WriteString(strconv.FormatInt(pts, 10))
		b.WriteString(`,"rank":"`)
		b.WriteString(rank)
		b.WriteString(`","voteWeight":`)
		b.WriteString(strconv.FormatInt(computeVoteWeight(pts), 10))
		b.WriteString(`,"labelsCreated":`)
		b.WriteString(strconv.FormatInt(st.LabelsCreated, 10))
		b.WriteString(`,"endorsementsReceived":`)
		b.WriteString(strconv.FormatInt(st.EndorsementsReceived, 10))
		b.WriteString(`,"notesSubmitted":`)
		b.WriteString(strconv.FormatInt(st.NotesSubmitted, 10))
		b.WriteString(`,"bountiesWon":`)
		b.WriteString(strconv.FormatInt(st.BountiesWon, 10))
		b.WriteString(`,"ugnotEarned":`)
		b.WriteString(strconv.FormatInt(st.UgnotEarned, 10))
		b.WriteByte('}')
	}
	b.WriteByte(']')
	return b.String()
}

// ListActivityJSON returns the most recent registry and bounty activity events as JSON.
func ListActivityJSON(limit int) string {
	if limit <= 0 || len(recentActivity) == 0 {
		return "[]"
	}
	if limit > maxRecentActivity {
		limit = maxRecentActivity
	}

	var b strings.Builder
	b.Grow(256)
	b.WriteByte('[')
	shown := 0
	for i := len(recentActivity) - 1; i >= 0 && shown < limit; i-- {
		if shown > 0 {
			b.WriteByte(',')
		}
		ev := recentActivity[i]
		b.WriteString(`{"kind":"`)
		b.WriteString(escapeJSON(ev.Kind))
		b.WriteString(`","target":"`)
		b.WriteString(escapeJSON(ev.Target.String()))
		b.WriteString(`","actor":"`)
		b.WriteString(escapeJSON(ev.Actor.String()))
		b.WriteString(`","detail":"`)
		b.WriteString(escapeJSON(ev.Detail))
		b.WriteString(`","blockHeight":`)
		b.WriteString(strconv.FormatInt(ev.BlockHeight, 10))
		b.WriteByte('}')
		shown++
	}
	b.WriteByte(']')
	return b.String()
}

func appendHistory(e *Entity, score int64) {
	e.TrustHistory = append(e.TrustHistory, score)
	if len(e.TrustHistory) > maxHistoryPoints {
		e.TrustHistory = e.TrustHistory[len(e.TrustHistory)-maxHistoryPoints:]
	}
}

func recordActivity(kind string, target, actor address, detail string, height int64) {
	recentActivity = append(recentActivity, &ActivityEvent{
		Kind:        kind,
		Target:      target,
		Actor:       actor,
		Detail:      detail,
		BlockHeight: height,
	})
	if len(recentActivity) > maxRecentActivity {
		recentActivity = recentActivity[len(recentActivity)-maxRecentActivity:]
	}
}

func encodeEntityJSON(e *Entity) string {
	status, _ := computeTrustStatus(e)
	score := computeTrustScore(e)

	var b strings.Builder
	b.Grow(320)
	b.WriteString(`{"address":"`)
	b.WriteString(escapeJSON(e.Address.String()))
	b.WriteString(`","name":"`)
	b.WriteString(escapeJSON(e.Name))
	b.WriteString(`","category":"`)
	b.WriteString(escapeJSON(e.Category))
	b.WriteString(`","note":"`)
	b.WriteString(escapeJSON(e.Note))
	b.WriteString(`","author":"`)
	b.WriteString(escapeJSON(e.Author.String()))
	b.WriteString(`","endorsements":`)
	b.WriteString(strconv.FormatInt(e.Endorsements, 10))
	b.WriteString(`,"flags":`)
	b.WriteString(strconv.FormatInt(e.Flags, 10))
	b.WriteString(`,"weightedEndorsements":`)
	b.WriteString(strconv.FormatInt(e.WeightedEndorsements, 10))
	b.WriteString(`,"weightedFlags":`)
	b.WriteString(strconv.FormatInt(e.WeightedFlags, 10))
	b.WriteString(`,"trustScore":`)
	b.WriteString(strconv.FormatInt(score, 10))
	b.WriteString(`,"status":"`)
	b.WriteString(status)
	b.WriteString(`","noteCount":`)
	b.WriteString(strconv.Itoa(len(e.Notes)))
	b.WriteString(`,"blockHeight":`)
	b.WriteString(strconv.FormatInt(e.BlockHeight, 10))
	b.WriteByte('}')
	return b.String()
}

// escapeJSON escapes strings according to RFC 8259 without relying on encoding/json.
func escapeJSON(s string) string {
	var b strings.Builder
	b.Grow(len(s))

	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(jsonHexChars[c>>4])
				b.WriteByte(jsonHexChars[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}

	return b.String()
}

func countRunes(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}