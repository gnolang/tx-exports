package policy

import (
	"strconv"
	"strings"
)

// DefaultMinAgeBlocks is the min-age policy's threshold when the club sets
// none: about one day at 3.5 seconds per block.
const DefaultMinAgeBlocks int64 = 24700

// Builtin describes a policy that ships with Fork Club.
type Builtin struct {
	Name        string
	Description string
	Params      string // parameters it reads, for display
	Fn          Func
}

// Builtins returns the built-in policies in display order. Open is first
// and is the default for new clubs.
func Builtins() []Builtin {
	return []Builtin{
		{"open", "Hides posts labelled hide or spam; folds off-topic, sensitive and retracted posts", "", Open},
		{"named", "Like open, and hides authors without a registered name", "", Named},
		{"min-age", "Like open, and hides authors whose first post is younger than N blocks", "blocks", MinAge},
		{"allowlist", "Like open, and hides everyone not on the list", "addrs (comma-separated)", Allowlist},
		{"no-retracted", "Like open, and hides posts their authors retracted", "", NoRetracted},
	}
}

// Base applies moderator labels and retraction. Every built-in starts here.
func Base(p Post, c Context) Visibility {
	if c.HasLabel(LabelHide) || c.HasLabel(LabelSpam) {
		return Hide
	}
	if c.HasLabel(LabelOffTopic) || c.HasLabel(LabelSensitive) || p.Retracted {
		return Collapse
	}
	return Show
}

// Open is the default policy: moderator labels decide.
func Open(p Post, c Context) Visibility {
	return Base(p, c)
}

// Named hides authors who have not registered a name.
func Named(p Post, c Context) Visibility {
	if p.AuthorName == "" {
		return Hide
	}
	return Base(p, c)
}

// MinAge hides authors whose first post in the commons is younger than the
// club's "blocks" parameter (DefaultMinAgeBlocks when unset or invalid).
func MinAge(p Post, c Context) Visibility {
	min := DefaultMinAgeBlocks
	if raw := c.Param("blocks"); raw != "" {
		if n, err := strconv.ParseInt(raw, 10, 64); err == nil && n >= 0 {
			min = n
		}
	}
	if p.AuthorFirstHeight <= 0 || c.Height-p.AuthorFirstHeight < min {
		return Hide
	}
	return Base(p, c)
}

// Allowlist hides everyone whose address is not in the club's "addrs"
// parameter, a comma-separated list of addresses.
func Allowlist(p Post, c Context) Visibility {
	if !inList(c.Param("addrs"), p.Author.String()) {
		return Hide
	}
	return Base(p, c)
}

// NoRetracted hides posts their authors retracted instead of folding them.
func NoRetracted(p Post, c Context) Visibility {
	if p.Retracted {
		return Hide
	}
	return Base(p, c)
}

func inList(list, item string) bool {
	for _, s := range strings.Split(list, ",") {
		if strings.TrimSpace(s) == item {
			return true
		}
	}
	return false
}
