package f2

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

type good struct{}

func (good) Page(title string, items []string) string {
	out := "# " + title + "\n\nIntro line.\n\n"
	for _, it := range items {
		out += "- " + it + "\n"
	}
	return out
}

type flat struct{} // heading without "# "

func (flat) Page(title string, items []string) string { return title }

type noItems struct{}

func (noItems) Page(title string, items []string) string { return "# " + title }

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", good{}))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", flat{}), "first line must be"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", noItems{}), "missing or out-of-order"))
}
