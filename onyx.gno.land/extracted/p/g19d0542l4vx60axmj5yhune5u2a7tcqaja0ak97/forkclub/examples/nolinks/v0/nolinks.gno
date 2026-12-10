// Package nolinks is an example Fork Club policy: it folds posts that
// contain links when their author has no registered name, a common shape
// of drive-by spam. Everything else follows the moderators' labels.
//
// It shows the whole recipe for a custom policy: one pure, top-level
// function in a /p/ package, built on policy.Base.
package nolinks

import (
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
)

// Visible is the policy function.
func Visible(p policy.Post, c policy.Context) policy.Visibility {
	if v := policy.Base(p, c); v != policy.Show {
		return v
	}
	if p.AuthorName == "" && hasLink(p.Body) {
		return policy.Collapse
	}
	return policy.Show
}

func hasLink(body string) bool {
	lower := strings.ToLower(body)
	return strings.Contains(lower, "http://") || strings.Contains(lower, "https://") ||
		strings.Contains(lower, "](")
}
