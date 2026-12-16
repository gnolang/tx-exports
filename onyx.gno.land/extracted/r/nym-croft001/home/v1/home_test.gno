package home

import (
	"strings"
	"testing"
)

func TestModeBHomeRendersAllComposedWidgets(t *testing.T) {
	out := Render("")
	for _, want := range []string{
		"Croft Team — Mode B Graduated Realm",
		"[GitHub](https://github.com/deyoungjohn/croft)",
		"### Updates",
		"### Guestbook",
		"### Tip Jar",
		"Graduated Mode B realm",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("Mode B home render missing %q:\n%s", want, out)
		}
	}
}
