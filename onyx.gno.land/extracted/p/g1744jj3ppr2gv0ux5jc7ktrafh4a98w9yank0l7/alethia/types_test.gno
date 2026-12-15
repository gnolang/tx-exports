package alethia

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestValidateClaim(t *testing.T) {
	uassert.NoError(t, ValidateClaim("BTC closed above $100,000 on Dec 15, 2026"))
	uassert.Error(t, ValidateClaim(""))
	uassert.Error(t, ValidateClaim("   "))
	uassert.Error(t, ValidateClaim(strings.Repeat("a", MaxClaimLength+1)))
}

func TestValidateLiveness(t *testing.T) {
	uassert.NoError(t, ValidateLiveness(MinLivenessBlocks))
	uassert.NoError(t, ValidateLiveness(DefaultLivenessBlocks))
	uassert.Error(t, ValidateLiveness(MinLivenessBlocks-1))
	uassert.Error(t, ValidateLiveness(MaxLivenessBlocks+1))
}

func TestFormatUgnot(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatUgnot(0))
	uassert.Equal(t, "1.00 GNOT", FormatUgnot(1_000_000))
	uassert.Equal(t, "1.50 GNOT", FormatUgnot(1_500_000))
	uassert.Equal(t, "0.05 GNOT", FormatUgnot(50_000))
}

func TestOutcomeBadge(t *testing.T) {
	uassert.Equal(t, "OPEN", OutcomeBadge(Assertion{Status: StatusOpen}))
	uassert.Equal(t, "DISPUTED", OutcomeBadge(Assertion{Status: StatusDisputed}))
	uassert.Equal(t, "TRUE", OutcomeBadge(Assertion{Status: StatusSettled, Outcome: true}))
	uassert.Equal(t, "FALSE", OutcomeBadge(Assertion{Status: StatusSettled, Outcome: false}))
}
