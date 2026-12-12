// Package tavernguide is an on-chain directory of Gno.land realms:
// builders register their realm, visitors rate it 1-5 stars and leave
// a short review, and the realm renders a leaderboard that newcomers
// (and AI agents) can browse without any off-chain backend.
//
// Anti-gaming rules enforced on-chain:
//   - one rating per address per entry; re-rating updates the totals
//   - entry owners cannot rate their own entry
//   - the leaderboard uses a smoothed score, so a single 5-star vote
//     cannot outrank a realm with many good ratings
//   - a realm path can be registered only once
package tavernguidev3

import (
	"strconv"
	"strings"
	"time"

	"chain"

	"gno.land/p/nt/avl/v0"
)

// Categories an entry can belong to.
const (
	CategoryGame   = "game"
	CategoryDeFi   = "defi"
	CategorySocial = "social"
	CategoryTool   = "tool"
	CategoryDAO    = "dao"
	CategoryOther  = "other"
)

var categories = []string{
	CategoryGame, CategoryDeFi, CategorySocial,
	CategoryTool, CategoryDAO, CategoryOther,
}

// Events emitted by this realm.
const (
	EventRegistered    = "EntryRegistered"
	EventUpdated       = "EntryUpdated"
	EventRated         = "EntryRated"
	EventRatingRemoved = "RatingRemoved"
)

const (
	maxNameLen        = 60
	maxDescriptionLen = 500
	maxReviewLen      = 1000

	// Leaderboard smoothing: score = (sum*100 + priorStars*priorWeight*100)
	// / (count + priorWeight). A 3.0-star prior with weight 3 keeps
	// one-vote entries honest while letting real consensus win.
	priorStarsX100 = 300
	priorWeight    = 3
)

type Entry struct {
	ID          int
	Name        string
	RealmPath   string
	Category    string
	Description string
	Owner       address
	CreatedAt   int64 // unix seconds (block time)
	ScoreSum    int   // sum of stars over current ratings
	RatingCount int
	ReviewCount int // ratings that carry review text
}

type Rating struct {
	Stars     int
	Review    string
	UpdatedAt int64
}

var (
	entries = avl.NewTree() // key: padded entry id -> *Entry
	ratings = avl.NewTree() // key: padded entry id + ":" + rater -> *Rating
	paths   = avl.NewTree() // key: realm path -> entry id (int)
	nextID  = 1
)

// RegisterRealm adds a realm to the guide and returns its entry id.
// The realm path must look like "gno.land/r/..." or "gno.land/p/..."
// and can be registered only once.
func RegisterRealm(cur realm, name, realmPath, category, description string) int {
	caller := cur.Previous().Address()

	name = strings.TrimSpace(name)
	realmPath = strings.TrimSpace(realmPath)
	description = strings.TrimSpace(description)

	if len(name) < 3 || len(name) > maxNameLen {
		panic("name must be 3-60 characters")
	}
	if !isRealmPath(realmPath) {
		panic("realm path must start with gno.land/r/ or gno.land/p/")
	}
	if !isCategory(category) {
		panic("unknown category: " + category)
	}
	if len(description) > maxDescriptionLen {
		panic("description too long (max 500 characters)")
	}
	if paths.Has(realmPath) {
		panic("this realm path is already registered")
	}

	id := nextID
	nextID++

	entry := &Entry{
		ID:          id,
		Name:        name,
		RealmPath:   realmPath,
		Category:    category,
		Description: description,
		Owner:       caller,
		CreatedAt:   time.Now().Unix(),
	}
	entries.Set(entryKey(id), entry)
	paths.Set(realmPath, id)

	chain.Emit(EventRegistered,
		"entryID", strconv.Itoa(id),
		"name", name,
		"realmPath", realmPath,
		"category", category,
		"owner", caller.String(),
	)
	return id
}

// UpdateEntry lets the entry owner revise the description and category.
// Name and realm path are immutable so ratings stay attached to the
// thing people actually reviewed.
func UpdateEntry(cur realm, entryID int, category, description string) {
	caller := cur.Previous().Address()
	entry := mustEntry(entryID)
	if entry.Owner != caller {
		panic("only the entry owner can update it")
	}
	if !isCategory(category) {
		panic("unknown category: " + category)
	}
	description = strings.TrimSpace(description)
	if len(description) > maxDescriptionLen {
		panic("description too long (max 500 characters)")
	}
	entry.Category = category
	entry.Description = description

	chain.Emit(EventUpdated,
		"entryID", strconv.Itoa(entryID),
		"category", category,
	)
}

// Rate gives an entry 1-5 stars and an optional review (max 1000
// chars). Rating again replaces the previous rating and adjusts the
// totals. Owners cannot rate their own entry.
func Rate(cur realm, entryID, stars int, review string) {
	caller := cur.Previous().Address()
	entry := mustEntry(entryID)
	if entry.Owner == caller {
		panic("owners cannot rate their own entry")
	}
	if stars < 1 || stars > 5 {
		panic("stars must be between 1 and 5")
	}
	review = strings.TrimSpace(review)
	if len(review) > maxReviewLen {
		panic("review too long (max 1000 characters)")
	}

	key := ratingKey(entryID, caller)
	if old := ratings.Get(key); old != nil {
		prev := old.(*Rating)
		entry.ScoreSum -= prev.Stars
		if prev.Review != "" {
			entry.ReviewCount--
		}
	} else {
		entry.RatingCount++
	}
	entry.ScoreSum += stars
	if review != "" {
		entry.ReviewCount++
	}
	ratings.Set(key, &Rating{
		Stars:     stars,
		Review:    review,
		UpdatedAt: time.Now().Unix(),
	})

	chain.Emit(EventRated,
		"entryID", strconv.Itoa(entryID),
		"rater", caller.String(),
		"stars", strconv.Itoa(stars),
	)
}

// RemoveRating withdraws the caller's rating from an entry.
func RemoveRating(cur realm, entryID int) {
	caller := cur.Previous().Address()
	entry := mustEntry(entryID)
	key := ratingKey(entryID, caller)
	old := ratings.Get(key)
	if old == nil {
		panic("you have not rated this entry")
	}
	prev := old.(*Rating)
	entry.ScoreSum -= prev.Stars
	entry.RatingCount--
	if prev.Review != "" {
		entry.ReviewCount--
	}
	ratings.Remove(key)

	chain.Emit(EventRatingRemoved,
		"entryID", strconv.Itoa(entryID),
		"rater", caller.String(),
	)
}

// EntryCount returns how many realms are registered.
func EntryCount() int {
	return entries.Size()
}

// GetEntry returns the entry with the given id, or nil.
func GetEntry(entryID int) *Entry {
	value := entries.Get(entryKey(entryID))
	if value == nil {
		return nil
	}
	return value.(*Entry)
}

// AverageX100 returns the plain average rating times 100
// (e.g. 450 means 4.50 stars), or 0 when unrated.
func AverageX100(entryID int) int {
	entry := GetEntry(entryID)
	if entry == nil || entry.RatingCount == 0 {
		return 0
	}
	return entry.ScoreSum * 100 / entry.RatingCount
}

// SmoothedScoreX100 is the leaderboard score: the average pulled
// toward a 3.0-star prior with weight 3 ratings.
func SmoothedScoreX100(entryID int) int {
	entry := GetEntry(entryID)
	if entry == nil {
		return 0
	}
	return smoothed(entry)
}

func smoothed(e *Entry) int {
	return (e.ScoreSum*100 + priorStarsX100*priorWeight) / (e.RatingCount + priorWeight)
}

// Leaderboard returns entry ids ordered by smoothed score (desc),
// then rating count (desc), then id (asc). Pass category "" for all.
func Leaderboard(category string, limit int) []int {
	var all []*Entry
	entries.Iterate("", "", func(key string, value any) bool {
		e := value.(*Entry)
		if category == "" || e.Category == category {
			all = append(all, e)
		}
		return false
	})
	sortEntries(all)
	ids := make([]int, 0, len(all))
	for _, e := range all {
		ids = append(ids, e.ID)
		if limit > 0 && len(ids) >= limit {
			break
		}
	}
	return ids
}

// RecentEntries returns the newest entry ids first.
func RecentEntries(limit int) []int {
	var ids []int
	entries.ReverseIterate("", "", func(key string, value any) bool {
		ids = append(ids, value.(*Entry).ID)
		return limit > 0 && len(ids) >= limit
	})
	return ids
}

// RatingsOf returns the current ratings for an entry, newest key order
// (by rater address). Used by the entry page.
func RatingsOf(entryID int) []RatingView {
	prefix := entryKey(entryID) + ":"
	var out []RatingView
	ratings.Iterate(prefix, prefix+"\xff", func(key string, value any) bool {
		r := value.(*Rating)
		out = append(out, RatingView{
			Rater:     strings.TrimPrefix(key, prefix),
			Stars:     r.Stars,
			Review:    r.Review,
			UpdatedAt: r.UpdatedAt,
		})
		return false
	})
	return out
}

// RatingView is a read-only view of one rating.
type RatingView struct {
	Rater     string
	Stars     int
	Review    string
	UpdatedAt int64
}

// Categories returns the supported category names.
func Categories() []string {
	out := make([]string, len(categories))
	copy(out, categories)
	return out
}

func mustEntry(entryID int) *Entry {
	entry := GetEntry(entryID)
	if entry == nil {
		panic("entry not found: " + strconv.Itoa(entryID))
	}
	return entry
}

func isCategory(c string) bool {
	for _, v := range categories {
		if v == c {
			return true
		}
	}
	return false
}

func isRealmPath(p string) bool {
	if strings.HasPrefix(p, "gno.land/r/") {
		return len(p) > len("gno.land/r/")
	}
	if strings.HasPrefix(p, "gno.land/p/") {
		return len(p) > len("gno.land/p/")
	}
	return false
}

func entryKey(id int) string {
	return padID(id)
}

func ratingKey(entryID int, rater address) string {
	return padID(entryID) + ":" + rater.String()
}

// padID zero-pads ids so lexicographic key order equals numeric order.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func sortEntries(list []*Entry) {
	// Insertion sort: entry counts are small and this keeps the
	// ordering rule explicit and auditable.
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && lessEntry(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
}

// lessEntry reports whether a ranks above b.
func lessEntry(a, b *Entry) bool {
	sa, sb := smoothed(a), smoothed(b)
	if sa != sb {
		return sa > sb
	}
	if a.RatingCount != b.RatingCount {
		return a.RatingCount > b.RatingCount
	}
	return a.ID < b.ID
}

// init initializes the realm state on deployment.
func init(cur realm) {}
