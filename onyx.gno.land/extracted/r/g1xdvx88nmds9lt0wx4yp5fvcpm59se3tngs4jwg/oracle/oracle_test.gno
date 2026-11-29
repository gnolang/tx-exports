package oracle

import (
	"testing"
)

func TestPriceGNOTMissing(t *testing.T) {
	price, updatedAt, ok := PriceGNOT("BTC")
	if ok {
		t.Fatalf("expected ok=false for missing token, got ok=true (price=%d, updatedAt=%d)", price, updatedAt)
	}
	if price != 0 || updatedAt != 0 {
		t.Fatalf("expected zero values for missing token, got price=%d updatedAt=%d", price, updatedAt)
	}
}

func TestSetAndGetPriceGNOT(cur realm, t *testing.T) {
	SetPrice(cross(cur), "btc", 123456789)

	price, updatedAt, ok := PriceGNOT("BTC")
	if !ok {
		t.Fatalf("expected ok=true after SetPrice")
	}
	if price != 123456789 {
		t.Fatalf("expected price=123456789, got %d", price)
	}
	if updatedAt <= 0 {
		t.Fatalf("expected positive updatedAt timestamp, got %d", updatedAt)
	}
}
