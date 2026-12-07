package leash

import (
	"math"
	"strings"
	"testing"
)

func TestRenderHome(t *testing.T) {
	if got := Render(""); !strings.Contains(got, "# Leash") {
		t.Errorf("Render(\"\") = %q, want a page titled Leash", got)
	}
}

func TestRenderUnknown(t *testing.T) {
	if got := Render("nope"); !strings.Contains(got, "Not found") {
		t.Errorf("Render(\"nope\") = %q, want Not found", got)
	}
}

func TestFormatAmount(t *testing.T) {
	tests := []struct {
		base     int64
		decimals int
		want     string
	}{
		{0, 6, "0"},
		{1, 6, "0.000001"},
		{123, 6, "0.000123"},
		{1_000_000, 6, "1"},
		{1_500_000, 6, "1.5"},
		{1_000_000_000, 6, "1000"},
		{math.MaxInt64, 6, "9223372036854.775807"},
		{42, 0, "42"},
	}
	for _, tt := range tests {
		if got := formatAmount(tt.base, tt.decimals); got != tt.want {
			t.Errorf("formatAmount(%d, %d) = %q, want %q", tt.base, tt.decimals, got, tt.want)
		}
	}
}
