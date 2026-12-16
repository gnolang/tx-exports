package oracle

import "testing"

func TestFixedPriceOracle(t *testing.T) {
	oracle := NewFixedPriceOracle(Ray)

	price, err := oracle.Price("base", "quote")
	if err != nil {
		t.Fatalf("FixedPriceOracle.Price returned error: %v", err)
	}
	if price != Ray {
		t.Fatalf("FixedPriceOracle.Price = %d, want %d", price, Ray)
	}

	// Zero price -> error
	zeroOracle := NewFixedPriceOracle(0)
	_, err = zeroOracle.Price("base", "quote")
	if err == nil {
		t.Fatalf("FixedPriceOracle with zero price should have failed")
	}
}

func TestTokenPriceRegistry(t *testing.T) {
	underlying := NewFixedPriceOracle(2 * Ray)
	registry := NewTokenPriceRegistry(underlying)

	// First call fetches from oracle
	price, err := registry.Price("base", "quote")
	if err != nil {
		t.Fatalf("registry.Price returned error: %v", err)
	}
	if price != 2*Ray {
		t.Fatalf("registry.Price = %d, want %d", price, 2*Ray)
	}

	// Second call uses cache (same result)
	price2, err := registry.Price("base", "quote")
	if err != nil {
		t.Fatalf("registry.Price (cached) returned error: %v", err)
	}
	if price2 != 2*Ray {
		t.Fatalf("registry.Price (cached) = %d, want %d", price2, 2*Ray)
	}

	// Different pair fetches again
	price3, err := registry.Price("other", "quote")
	if err != nil {
		t.Fatalf("registry.Price (new pair) returned error: %v", err)
	}
	if price3 != 2*Ray {
		t.Fatalf("registry.Price (new pair) = %d, want %d", price3, 2*Ray)
	}
}
