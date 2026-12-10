// Package tavernlens is a due-diligence board for Gno.land realms.
//
// Anyone can register a realm path (for example gno.land/r/demo/counter)
// with a name and a category. Anyone can then review a registered realm
// with a score from 1 to 5 and a short comment. One review per address
// per realm; reviewing again updates the earlier review instead of
// adding a second one. Average scores are stored as score*10 so that
// 4.5 is kept as 45 and no floating point is needed.
//
// Read functions (GetRealm, RealmCount, AverageScore, TopRealms, Render)
// cost nothing to call. RegisterRealm and ReviewRealm are the only two
// functions that change state.
package tavernlens

import (
	"strconv"
	"strings"
)

// Categories a realm can be registered under.
var categories = map[string]bool{
	"tool":  true,
	"defi":  true,
	"game":  true,
	"social": true,
	"infra": true,
	"other": true,
}

// RealmEntry is one registered realm on the board.
type RealmEntry struct {
	ID          int
	Path        string
	Name        string
	Category    string
	Submitter   address
	ReviewCount int
	TotalScore  int
}

// Review is one community review of one registered realm.
type Review struct {
	RealmID  int
	Reviewer address
	Score    int
	Comment  string
}

var (
	realms  []RealmEntry
	reviews []Review
	nextID  = 1
)

// RegisterRealm adds a realm path to the board and returns its new ID.
// It returns 0 when the input is invalid or the path is already on the
// board: the path must start with "gno.land/r/", the name must be 1-80
// characters, and the category must be one of tool, defi, game, social,
// infra or other.
func RegisterRealm(cur realm, path, name, category string) int {
	if !strings.HasPrefix(path, "gno.land/r/") || len(path) < 13 || len(path) > 120 {
		return 0
	}
	if len(name) < 1 || len(name) > 80 {
		return 0
	}
	if !categories[category] {
		return 0
	}
	for _, r := range realms {
		if r.Path == path {
			return 0
		}
	}
	id := nextID
	nextID++
	realms = append(realms, RealmEntry{
		ID:        id,
		Path:      path,
		Name:      name,
		Category:  category,
		Submitter: cur.Previous().Address(),
	})
	return id
}

// ReviewRealm records a review for a registered realm.
// It returns 1 for a new review, 0 when an earlier review by the same
// address was updated, and -1 when the input is invalid: unknown realm
// id, a score outside 1-5, or a comment longer than 280 characters.
func ReviewRealm(cur realm, id, score int, comment string) int {
	if score < 1 || score > 5 {
		return -1
	}
	if len(comment) > 280 {
		return -1
	}
	idx := -1
	for i, r := range realms {
		if r.ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return -1
	}
	reviewer := cur.Previous().Address()
	for i, rv := range reviews {
		if rv.RealmID == id && rv.Reviewer == reviewer {
			realms[idx].TotalScore += score - rv.Score
			reviews[i].Score = score
			reviews[i].Comment = comment
			return 0
		}
	}
	reviews = append(reviews, Review{
		RealmID:  id,
		Reviewer: reviewer,
		Score:    score,
		Comment:  comment,
	})
	realms[idx].ReviewCount++
	realms[idx].TotalScore += score
	return 1
}

// RealmCount returns how many realms are on the board.
func RealmCount() int {
	return len(realms)
}

// AverageScore returns a realm's average review score times 10
// (45 means 4.5). It returns 0 for an unknown realm or no reviews.
func AverageScore(id int) int {
	for _, r := range realms {
		if r.ID == id {
			if r.ReviewCount == 0 {
				return 0
			}
			return r.TotalScore * 10 / r.ReviewCount
		}
	}
	return 0
}

// GetRealm returns one registered realm: path, name, category,
// submitter, review count and average score times 10.
// Empty values and 0 counts mean the id is not on the board.
func GetRealm(id int) (string, string, string, address, int, int) {
	for _, r := range realms {
		if r.ID == id {
			return r.Path, r.Name, r.Category, r.Submitter, r.ReviewCount, AverageScore(id)
		}
	}
	return "", "", "", address(""), 0, 0
}

// TopRealms returns up to n realms as one line per realm:
// "id|path|name|category|avgX10|reviewCount", ordered by average
// score (highest first), then review count, then id.
func TopRealms(n int) string {
	sorted := sortedRealms()
	if n < 0 || n > len(sorted) {
		n = len(sorted)
	}
	var lines []string
	for i := 0; i < n; i++ {
		r := sorted[i]
		lines = append(lines, strconv.Itoa(r.ID)+"|"+r.Path+"|"+r.Name+"|"+r.Category+"|"+strconv.Itoa(AverageScore(r.ID))+"|"+strconv.Itoa(r.ReviewCount))
	}
	return strings.Join(lines, "\n")
}

// sortedRealms returns a copy of the board ordered by average score
// (highest first), then review count (most first), then id (lowest first).
// It sorts by hand: the Gno sort package has no Slice helper.
func sortedRealms() []RealmEntry {
	out := make([]RealmEntry, len(realms))
	copy(out, realms)
	less := func(a, b RealmEntry) bool {
		ai := AverageScore(a.ID)
		aj := AverageScore(b.ID)
		if ai != aj {
			return ai > aj
		}
		if a.ReviewCount != b.ReviewCount {
			return a.ReviewCount > b.ReviewCount
		}
		return a.ID < b.ID
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && less(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// formatAvg turns an average-times-10 value into a readable score
// such as "4.5" or "0.0".
func formatAvg(avgX10 int) string {
	return strconv.Itoa(avgX10/10) + "." + strconv.Itoa(avgX10%10)
}
