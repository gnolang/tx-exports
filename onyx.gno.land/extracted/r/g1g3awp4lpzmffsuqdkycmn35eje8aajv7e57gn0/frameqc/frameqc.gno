// Package frameqc is FrameQC: on-chain attestation and four-dimension
// aesthetic scoring for AI-generated video.
//
// A creator registers a work by title and content hash (e.g. the SHA-256 of
// the video file). The hash is the proof: it pins exactly which bytes were
// judged, and the same hash can never be registered twice. Reviewers then
// score the work on four dimensions, each 0-100:
//
//   - Composition (构图)
//   - Color       (色彩)
//   - Lighting    (光影)
//   - Motion      (动态流畅度)
//
// The realm keeps every individual score, computes per-dimension averages
// and an overall score (the mean of the four dimensions), and renders a
// public leaderboard as its Render page. No backend, no coins: the rules
// below are enforced by the realm itself, not by a frontend.
//
// Rules enforced by the realm:
//   - one registration per content hash (no re-registering the same work)
//   - the author cannot review their own work
//   - one review per reviewer per work (scores are final, no editing)
//   - every dimension score must be within 0-100
//
// The core logic lives in plain functions that take the caller as a string,
// so it can be unit tested without a chain context. The exported crossing
// functions only read the caller from the realm context and delegate.
package frameqc

import (
	"strconv"
	"strings"
	"time"
)

const (
	maxWorks          = 500
	maxReviewsPerWork = 200
	maxTitleLen       = 100
	maxURILen         = 200
	minHashLen        = 32 // e.g. MD5 hex; SHA-256 hex is 64
	maxHashLen        = 128
	minScore          = 0
	maxScore          = 100
)

// Review is one reviewer's four-dimension score for one work.
type Review struct {
	Reviewer    string
	Composition int
	Color       int
	Lighting    int
	Motion      int
	At          int64 // unix seconds
}

// Work is one registered AI video work.
type Work struct {
	ID           int
	Author       string
	Title        string
	ContentHash  string // lowercase hex, unique across the realm
	URI          string // optional public link to view the work
	RegisteredAt int64  // unix seconds
	Reviews      []Review
}

var (
	works  []*Work
	byHash = map[string]int{} // content hash -> work id
)

// --- core logic (caller passed in, directly testable) ---

// cleanText strips characters that would break the Render Markdown layout.
func cleanText(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	return strings.TrimSpace(s)
}

func isHex(s string) bool {
	for _, c := range s {
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok {
			return false
		}
	}
	return len(s) > 0
}

func mustWork(id int) *Work {
	if id < 0 || id >= len(works) {
		panic("frameqc: unknown work id")
	}
	return works[id]
}

func registerWork(caller, title, contentHash, uri string, now int64) int {
	if len(works) >= maxWorks {
		panic("frameqc: work registry is full")
	}
	title = cleanText(title)
	if title == "" || len(title) > maxTitleLen {
		panic("frameqc: title must be 1-100 characters")
	}
	contentHash = strings.ToLower(strings.TrimSpace(contentHash))
	if len(contentHash) < minHashLen || len(contentHash) > maxHashLen || !isHex(contentHash) {
		panic("frameqc: content hash must be 32-128 hex characters (e.g. SHA-256)")
	}
	if _, dup := byHash[contentHash]; dup {
		panic("frameqc: this content hash is already registered")
	}
	uri = cleanText(uri)
	if len(uri) > maxURILen {
		panic("frameqc: uri too long (max 200 characters)")
	}
	if uri != "" && !strings.HasPrefix(uri, "https://") && !strings.HasPrefix(uri, "http://") {
		panic("frameqc: uri must start with http:// or https://")
	}
	w := &Work{
		ID:           len(works),
		Author:       caller,
		Title:        title,
		ContentHash:  contentHash,
		URI:          uri,
		RegisteredAt: now,
	}
	works = append(works, w)
	byHash[contentHash] = w.ID
	return w.ID
}

func checkScore(name string, v int) {
	if v < minScore || v > maxScore {
		panic("frameqc: " + name + " score must be 0-100")
	}
}

func reviewWork(caller string, id, composition, color, lighting, motion int, now int64) string {
	w := mustWork(id)
	if caller == w.Author {
		panic("frameqc: the author cannot review their own work")
	}
	checkScore("composition", composition)
	checkScore("color", color)
	checkScore("lighting", lighting)
	checkScore("motion", motion)
	if len(w.Reviews) >= maxReviewsPerWork {
		panic("frameqc: this work already has the maximum number of reviews")
	}
	for _, r := range w.Reviews {
		if r.Reviewer == caller {
			panic("frameqc: already reviewed this work; scores are final")
		}
	}
	w.Reviews = append(w.Reviews, Review{
		Reviewer:    caller,
		Composition: composition,
		Color:       color,
		Lighting:    lighting,
		Motion:      motion,
		At:          now,
	})
	return "review recorded for work " + strconv.Itoa(id) +
		" (" + strconv.Itoa(len(w.Reviews)) + " reviews, overall " + formatAvg(overallX100(w)) + ")"
}

// Dimension averages are kept as integers scaled by 100 (e.g. 8750 = 87.50)
// so the realm needs no floating point and rendering is exact.

// avgX100 returns the average of one dimension, scaled by 100.
// dim: 0 composition, 1 color, 2 lighting, 3 motion.
func avgX100(w *Work, dim int) int {
	if len(w.Reviews) == 0 {
		return 0
	}
	sum := 0
	for _, r := range w.Reviews {
		switch dim {
		case 0:
			sum += r.Composition
		case 1:
			sum += r.Color
		case 2:
			sum += r.Lighting
		case 3:
			sum += r.Motion
		}
	}
	return sum * 100 / len(w.Reviews)
}

// overallX100 is the mean of the four dimension averages, scaled by 100.
func overallX100(w *Work) int {
	if len(w.Reviews) == 0 {
		return 0
	}
	return (avgX100(w, 0) + avgX100(w, 1) + avgX100(w, 2) + avgX100(w, 3)) / 4
}

func formatAvg(x100 int) string {
	whole := x100 / 100
	frac := x100 % 100
	s := strconv.Itoa(whole) + "."
	if frac < 10 {
		s += "0"
	}
	return s + strconv.Itoa(frac)
}

// rankedIDs returns work ids ordered for the leaderboard: reviewed works
// first by overall score (desc), ties broken by review count (desc) then
// registration order (asc); unreviewed works follow in registration order.
func rankedIDs() []int {
	ids := make([]int, len(works))
	for i := range works {
		ids[i] = i
	}
	// Insertion sort: the registry is capped at maxWorks, so O(n^2) is fine
	// and keeps the realm free of extra imports.
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && ranksBefore(ids[j], ids[j-1]); j-- {
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}
	return ids
}

func ranksBefore(a, b int) bool {
	wa, wb := works[a], works[b]
	ra, rb := len(wa.Reviews) > 0, len(wb.Reviews) > 0
	if ra != rb {
		return ra
	}
	if !ra {
		return a < b
	}
	oa, ob := overallX100(wa), overallX100(wb)
	if oa != ob {
		return oa > ob
	}
	if len(wa.Reviews) != len(wb.Reviews) {
		return len(wa.Reviews) > len(wb.Reviews)
	}
	return a < b
}

// --- exported crossing functions (what gnokey calls) ---

// RegisterWork registers a work by title and content hash and returns its
// id. uri is an optional public link where reviewers can watch the work.
func RegisterWork(cur realm, title, contentHash, uri string) int {
	return registerWork(cur.Previous().Address().String(), title, contentHash, uri, time.Now().Unix())
}

// ReviewWork records the caller's four-dimension score (each 0-100) for a
// work. The author cannot review their own work, and each reviewer gets
// exactly one final review per work.
func ReviewWork(cur realm, id, composition, color, lighting, motion int) string {
	return reviewWork(cur.Previous().Address().String(), id, composition, color, lighting, motion, time.Now().Unix())
}

// --- read-only getters ---

// WorkCount returns how many works were ever registered.
func WorkCount() int { return len(works) }

// GetWork returns the public fields of one work.
func GetWork(id int) (title, author, contentHash, uri string, registeredAt int64, reviewCount int, found bool) {
	if id < 0 || id >= len(works) {
		return "", "", "", "", 0, 0, false
	}
	w := works[id]
	return w.Title, w.Author, w.ContentHash, w.URI, w.RegisteredAt, len(w.Reviews), true
}

// Scores returns the review count and the per-dimension and overall
// averages for a work, each scaled by 100 (8750 means 87.50).
func Scores(id int) (reviews, composition, color, lighting, motion, overall int, found bool) {
	if id < 0 || id >= len(works) {
		return 0, 0, 0, 0, 0, 0, false
	}
	w := works[id]
	return len(w.Reviews), avgX100(w, 0), avgX100(w, 1), avgX100(w, 2), avgX100(w, 3), overallX100(w), true
}

// HasReviewed reports whether an address has already reviewed a work.
func HasReviewed(id int, who address) bool {
	if id < 0 || id >= len(works) {
		return false
	}
	for _, r := range works[id].Reviews {
		if r.Reviewer == who.String() {
			return true
		}
	}
	return false
}

// WorkIDByHash looks a work up by its content hash; -1 if not registered.
func WorkIDByHash(contentHash string) int {
	id, ok := byHash[strings.ToLower(strings.TrimSpace(contentHash))]
	if !ok {
		return -1
	}
	return id
}

// --- Render (the gnoweb leaderboard) ---

func shortAddr(a string) string {
	if len(a) > 16 {
		return a[:8] + "..." + a[len(a)-4:]
	}
	return a
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# FrameQC — AI Video Quality Attestation\n\n")
	b.WriteString("Every work below is pinned by its content hash, and every score is " +
		"recorded on-chain by its reviewer. Works are judged on four dimensions, " +
		"each 0-100: **composition**, **color**, **lighting** and **motion** " +
		"(dynamic fluency). The overall score is the mean of the four. " +
		"Authors cannot review their own work, and each reviewer scores a work " +
		"exactly once — the leaderboard cannot be quietly edited afterwards.\n\n")
	if len(works) == 0 {
		b.WriteString("No works registered yet. Register the first one with `RegisterWork`.\n")
		return b.String()
	}
	b.WriteString("## Leaderboard\n\n")
	b.WriteString("| Rank | Work | Overall | Composition | Color | Lighting | Motion | Reviews | Author |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n")
	rank := 0
	for _, id := range rankedIDs() {
		w := works[id]
		if len(w.Reviews) == 0 {
			b.WriteString("| — | **" + w.Title + "** (id " + strconv.Itoa(w.ID) + ") | unreviewed | — | — | — | — | 0 | `" + shortAddr(w.Author) + "` |\n")
			continue
		}
		rank++
		b.WriteString("| " + strconv.Itoa(rank) +
			" | **" + w.Title + "** (id " + strconv.Itoa(w.ID) + ")" +
			" | **" + formatAvg(overallX100(w)) + "**" +
			" | " + formatAvg(avgX100(w, 0)) +
			" | " + formatAvg(avgX100(w, 1)) +
			" | " + formatAvg(avgX100(w, 2)) +
			" | " + formatAvg(avgX100(w, 3)) +
			" | " + strconv.Itoa(len(w.Reviews)) +
			" | `" + shortAddr(w.Author) + "` |\n")
	}
	b.WriteString("\nOpen a work page with the path set to its id, e.g. `0`, " +
		"to see its content hash and every individual review.\n")
	return b.String()
}

func renderWork(id int) string {
	w := mustWork(id)
	var b strings.Builder
	b.WriteString("# " + w.Title + "\n\n")
	b.WriteString("- Work id: " + strconv.Itoa(w.ID) + "\n")
	b.WriteString("- Author: `" + w.Author + "`\n")
	b.WriteString("- Content hash: `" + w.ContentHash + "`\n")
	if w.URI != "" {
		b.WriteString("- Watch: " + w.URI + "\n")
	}
	b.WriteString("- Registered at unix: " + strconv.FormatInt(w.RegisteredAt, 10) + "\n")
	if len(w.Reviews) == 0 {
		b.WriteString("\nNo reviews yet. Be the first to score it with `ReviewWork`.\n")
		return b.String()
	}
	b.WriteString("\n## Scores (" + strconv.Itoa(len(w.Reviews)) + " reviews)\n\n")
	b.WriteString("| Dimension | Average |\n| --- | --- |\n")
	b.WriteString("| Composition | " + formatAvg(avgX100(w, 0)) + " |\n")
	b.WriteString("| Color | " + formatAvg(avgX100(w, 1)) + " |\n")
	b.WriteString("| Lighting | " + formatAvg(avgX100(w, 2)) + " |\n")
	b.WriteString("| Motion | " + formatAvg(avgX100(w, 3)) + " |\n")
	b.WriteString("| **Overall** | **" + formatAvg(overallX100(w)) + "** |\n")
	b.WriteString("\n## Individual reviews\n\n")
	b.WriteString("| Reviewer | Composition | Color | Lighting | Motion |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, r := range w.Reviews {
		b.WriteString("| `" + shortAddr(r.Reviewer) + "`" +
			" | " + strconv.Itoa(r.Composition) +
			" | " + strconv.Itoa(r.Color) +
			" | " + strconv.Itoa(r.Lighting) +
			" | " + strconv.Itoa(r.Motion) + " |\n")
	}
	return b.String()
}

// Render draws the board: "" is the leaderboard, "<id>" is one work.
func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "w/"))
	if err != nil || id < 0 || id >= len(works) {
		return "# FrameQC\n\nNo such work. See the leaderboard for the full list.\n"
	}
	return renderWork(id)
}
