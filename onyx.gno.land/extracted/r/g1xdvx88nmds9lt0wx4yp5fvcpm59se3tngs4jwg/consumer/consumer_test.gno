package consumer

import (
	"testing"

	"gno.land/r/g1xdvx88nmds9lt0wx4yp5fvcpm59se3tngs4jwg/oracle"
)

func TestCrossRealmRead(cur realm, t *testing.T) {
	if _, _, ok := ReadPrice("ETH"); ok {
		t.Fatalf("expected ok=false before oracle has ETH price")
	}

	oracle.SetPrice(cross(cur), "ETH", 987654321)

	price, updatedAt, ok := ReadPrice("ETH")
	if !ok {
		t.Fatalf("expected ok=true after oracle.SetPrice")
	}
	if price != 987654321 {
		t.Fatalf("expected price=987654321, got %d", price)
	}
	if updatedAt <= 0 {
		t.Fatalf("expected positive updatedAt, got %d", updatedAt)
	}
}
