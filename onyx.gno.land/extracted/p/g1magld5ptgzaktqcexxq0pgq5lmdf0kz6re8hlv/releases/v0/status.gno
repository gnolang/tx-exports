package releases

import "strings"

// Status is where a release stands. It is stored on the release, except
// Latest, which is computed: the newest Supported release of a project is its
// Latest, and storing that would mean rewriting the previous one every time a
// new version ships.
type Status int

const (
	// Draft is listed but not announced: the code may not be on chain yet.
	Draft Status = iota
	// Prerelease is on chain and usable, with no promise attached.
	Prerelease
	// Supported is a release its owner still answers for.
	Supported
	// Latest is the newest Supported release. Computed, never stored.
	Latest
	// Deprecated still works, says so, and goes read-only at its sunset.
	Deprecated
	// Yanked was withdrawn: it stays listed, because a version that existed
	// cannot un-exist, and every write is refused.
	Yanked
	// Vulnerable has a known flaw: it stays listed and everything is refused.
	Vulnerable
)

var statusWords = []string{"draft", "prerelease", "supported", "latest", "deprecated", "yanked", "vulnerable"}

var statusEmoji = []string{"📝", "🧪", "✅", "🌟", "⚠️", "🚫", "🔴"}

// statusSeverity orders statuses by how much a reader should worry, so a
// table can sort on it and a dashboard can pick the worst one. Draft and
// Prerelease tie: neither is a promise.
var statusSeverity = []int{2, 2, 1, 0, 3, 4, 5}

func (s Status) valid() bool { return s >= Draft && s <= Vulnerable }

// String is the lower-case word, the same one ParseStatus reads back.
func (s Status) String() string {
	if !s.valid() {
		return "unknown"
	}
	return statusWords[s]
}

// Emoji is the one-glyph form a table shows in front of the word.
func (s Status) Emoji() string {
	if !s.valid() {
		return "❓"
	}
	return statusEmoji[s]
}

// Label is the emoji and the word together, "⚠️ deprecated".
func (s Status) Label() string { return s.Emoji() + " " + s.String() }

// Severity is 0 for Latest and grows with how much a reader should worry:
// Supported 1, Draft and Prerelease 2, Deprecated 3, Yanked 4, Vulnerable 5.
func (s Status) Severity() int {
	if !s.valid() {
		return statusSeverity[Vulnerable]
	}
	return statusSeverity[s]
}

// Storable reports whether an owner may set this status. Latest is refused,
// since it is derived from the others.
func (s Status) Storable() bool { return s.valid() && s != Latest }

// ParseStatus reads a status word, case-insensitively. ok is false for
// anything else, "latest" included, since a stored Latest would lie the moment
// a newer release ships.
func ParseStatus(raw string) (Status, bool) {
	w := strings.ToLower(strings.TrimSpace(raw))
	for i, word := range statusWords {
		if word == w && Status(i).Storable() {
			return Status(i), true
		}
	}
	return Draft, false
}
