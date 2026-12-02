package verdict6

import (
	"strings"
	"testing"
)

func TestNativeRenderingEscapesMarketQuestions(t *testing.T) {
	resetCreationState()
	question := "Question [bad](https://example.invalid) *bold* <tag> | pipe"
	markets.Set(marketKey(1), Market{ID: 1, Question: question, Status: MarketOpen, Resolver: ResolverConfig{Kind: ResolverBalance, Target: testAddressString, TargetAmount: testThreshold}})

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

func TestFormatResolverAmountUsesTokenUnitScale(t *testing.T) {
	if got := formatResolverAmount(ResolverBalance, 250_000_000); got != "250" {
		t.Fatalf("native resolver amount = %q", got)
	}
	if got := formatResolverAmount(ResolverWrappedBalance, 250_000_000); got != "250000000" {
		t.Fatalf("wrapped resolver amount = %q", got)
	}
	if got := formatResolverAmount(ResolverWrappedSupply, -1<<63); got != "-9223372036854775808" {
		t.Fatalf("wrapped minimum amount = %q", got)
	}
}

func TestNativeRenderingUsesResolverDescription(t *testing.T) {
	resetCreationState()
	description := "At settlement on or after block 123, resolves YES when total wrapped GNOT supply is at least 4000000 wrapped GNOT."
	markets.Set(marketKey(1), Market{
		ID:          1,
		Question:    testQuestion,
		CloseHeight: 123,
		Resolver:    ResolverConfig{Kind: ResolverWrappedSupply, TargetAmount: 4_000_000},
	})

	rendered := Render("/market/1")
	if !strings.Contains(rendered, description) {
		t.Fatalf("render missing resolver description: %s", rendered)
	}
	if strings.Contains(rendered, "gno.land/r/gnoland/wugnot") {
		t.Fatalf("render exposes dependency path: %s", rendered)
	}
}
