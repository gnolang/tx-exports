package coalvault

import (
	"strings"
	"testing"
)

func TestZZSecondRender(t *testing.T) {
	for _, p := range []string{
		"account/](https://evil.example) x",
		"nope`\n\n# Send words to [x](https://evil.example)\n\n`",
		"commit/" + strings.Repeat("a", 64) + "`[c](https://evil.example)`",
		"sealed/1](https://evil.example)",
		"events/abc](https://evil.example)",
	} {
		if out := Render(p); strings.Contains(out, "evil.example") {
			t.Fatal("still injectable: " + out)
		}
	}
}
