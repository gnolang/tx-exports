package registry

import "testing"

func TestAppendUsesExpectedHead(t *testing.T) {
	a := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	b := address("g1ts5s8frjjfwjzg4ld3yu589rh3cgavf4ljyuma")
	first := "0000000000000000000000000000000000000000000000000000000000000000"
	second := "1111111111111111111111111111111111111111111111111111111111111111"
	entry, ok := New("audit", a, first)
	if !ok || entry.Version() != 1 {
		t.Fatal("expected initial version")
	}
	if _, ok := entry.Append(b, first, second); ok {
		t.Fatal("unexpected issuer should be rejected")
	}
	next, ok := entry.Append(a, first, second)
	if !ok || next.Digest() != second || next.Previous() != first || next.Version() != 2 {
		t.Fatal("expected a linked version")
	}
	if _, ok := next.Append(a, first, first); ok {
		t.Fatal("an outdated head should be rejected")
	}
}
