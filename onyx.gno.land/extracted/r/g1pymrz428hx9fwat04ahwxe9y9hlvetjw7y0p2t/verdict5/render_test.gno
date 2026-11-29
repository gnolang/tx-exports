package verdict5

import (
	"strings"
	"testing"
)

func TestNativeRenderingEscapesMarketQuestions(t *testing.T) {
	resetCreationState()
	question := "Question [bad](https://example.invalid) *bold* <tag> | pipe"
	markets.Set(marketKey(1), Market{ID: 1, Question: question, Status: MarketOpen})

	for _, path := range []string{"/", "/market/1"} {
		rendered := Render(path)
		if strings.Contains(rendered, question) || strings.Contains(rendered, "[bad](https://example.invalid)") {
			t.Fatalf("rendered unescaped question at %q: %s", path, rendered)
		}
		if !strings.Contains(rendered, `Question \[bad\]\(https://example.invalid\) \*bold\* \<tag\> \| pipe`) {
			t.Fatalf("missing escaped question at %q: %s", path, rendered)
		}
	}
}

func TestFormatGnotHandlesMinimumInt64(t *testing.T) {
	if got := formatGnot(-1 << 63); got != "-9223372036854.775808" {
		t.Fatalf("formatGnot minimum = %q", got)
	}
}
