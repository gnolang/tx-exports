package loreweave_quests

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	lw "gno.land/p/nym-loreweave001/loreweave"
	loreweave "gno.land/r/nym-loreweave001/loreweave"
)

const (
	MaxQuestTitleLen = 100
	MaxQuestDescLen  = 1000
	MaxOutcomeLen    = 500
)

// Quest represents an on-chain RPG quest bound to verified Canon lore from Loreweave.
type Quest struct {
	ID          string
	WorldID     string
	Title       string
	Description string
	HeroID      string
	HeroName    string
	PlaceID     string
	PlaceName   string
	Creator     address
	CreatedAt   time.Time
	Completed   bool
	CompletedBy address
	OutcomeNote string
	CompletedAt time.Time
}

var (
	quests      = avl.NewTree() // questID (qst_000001) -> *Quest
	nextQuestID = 0
)

func callerAddr(cur realm) address {
	if prev := cur.Previous(); prev.Address() != "" && prev.PkgPath() != cur.PkgPath() {
		return prev.Address()
	}
	return unsafe.OriginCaller()
}

func formatQuestID(n int) string {
	s := strconv.Itoa(n)
	if len(s) < 6 {
		s = strings.Repeat("0", 6-len(s)) + s
	}
	return "qst_" + s
}

// CreateQuest creates a new quest on the Quest Board.
// Enforces live cross-realm Canon verification: both heroID (character) and placeID (place)
// MUST be locked Canon entities in the same World on gno.land/r/nym-loreweave001/loreweave.
func CreateQuest(cur realm, title, description, heroID, placeID string) string {
	caller := callerAddr(cur)
	if caller == "" {
		panic("caller address is required")
	}

	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" || len(title) > MaxQuestTitleLen {
		panic("quest title must be 1 to 100 characters")
	}
	if description == "" || len(description) > MaxQuestDescLen {
		panic("quest description must be 1 to 1000 characters")
	}

	// Cross-realm Canon verification against r/nym-loreweave001/loreweave.
	if !loreweave.IsCanon(heroID) {
		panic("hero entity must be Canon in Loreweave before embarking on a quest")
	}
	if !loreweave.IsCanon(placeID) {
		panic("place entity must be Canon in Loreweave before embarking on a quest")
	}

	hero, ok := loreweave.GetEntity(heroID)
	if !ok {
		panic("hero entity not found in Loreweave")
	}
	place, ok := loreweave.GetEntity(placeID)
	if !ok {
		panic("place entity not found in Loreweave")
	}

	if hero.Type != lw.TypeCharacter {
		panic("heroID must reference a character entity in Loreweave")
	}
	if place.Type != lw.TypePlace {
		panic("placeID must reference a place entity in Loreweave")
	}
	if hero.WorldID != place.WorldID {
		panic("hero and place must belong to the same Loreweave World")
	}

	nextQuestID++
	id := formatQuestID(nextQuestID)
	q := &Quest{
		ID:          id,
		WorldID:     hero.WorldID,
		Title:       title,
		Description: description,
		HeroID:      hero.ID,
		HeroName:    hero.Name,
		PlaceID:     place.ID,
		PlaceName:   place.Name,
		Creator:     caller,
		CreatedAt:   time.Now(),
	}
	quests.Set(id, q)
	return id
}

// CompleteQuest marks an active quest as completed and records the outcome note.
func CompleteQuest(cur realm, questID, outcomeNote string) {
	caller := callerAddr(cur)
	if caller == "" {
		panic("caller address is required")
	}
	v := quests.Get(questID)
	if v == nil {
		panic("quest not found")
	}
	q := v.(*Quest)
	if q.Completed {
		panic("quest is already completed")
	}
	outcomeNote = strings.TrimSpace(outcomeNote)
	if outcomeNote == "" || len(outcomeNote) > MaxOutcomeLen {
		panic("outcome note must be 1 to 500 characters")
	}

	q.Completed = true
	q.CompletedBy = caller
	q.OutcomeNote = outcomeNote
	q.CompletedAt = time.Now()
}

// GetQuest returns a safe value copy of a Quest by ID.
func GetQuest(questID string) (Quest, bool) {
	v := quests.Get(questID)
	if v == nil {
		return Quest{}, false
	}
	return *v.(*Quest), true
}

// QuestCount returns the total number of quests on the board.
func QuestCount() int {
	return quests.Size()
}
