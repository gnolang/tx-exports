package pasarmalam

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestMarketFlow(cur realm, t *testing.T) {
	vendor := testutils.TestAddress("vendor")
	customer := testutils.TestAddress("customer")

	// Vendor opens a stall and builds a menu.
	testing.SetRealm(testutils.NewUserRealm(vendor))
	id := OpenStall(cross(cur), "Sate Pak Haji")
	AddDish(cross(cur), id, "Sate Ayam", 250000)
	AddDish(cross(cur), id, "Es Teh", 50000)
	if StallCount() != 1 {
		t.Fatalf("expected 1 stall, got %d", StallCount())
	}

	// A stranger cannot edit the menu.
	testing.SetRealm(testutils.NewUserRealm(customer))
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("expected panic when stranger edits menu")
			}
		}()
		AddDish(cross(cur), id, "Hacked Dish", 1)
	}()

	// Customer orders; queue grows.
	ticket := PlaceOrder(cross(cur), id, "Sate Ayam", 2)
	if QueueLength(id) != 1 {
		t.Fatalf("expected queue 1, got %d", QueueLength(id))
	}

	// Cannot rate before being served.
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("expected panic rating unserved order")
			}
		}()
		RateStall(cross(cur), ticket, 5)
	}()

	// Vendor serves; customer rates 5 stars; queue empties.
	testing.SetRealm(testutils.NewUserRealm(vendor))
	ServeOrder(cross(cur), ticket)
	if QueueLength(id) != 0 {
		t.Fatalf("expected queue 0, got %d", QueueLength(id))
	}
	testing.SetRealm(testutils.NewUserRealm(customer))
	RateStall(cross(cur), ticket, 5)

	// Double rating is rejected.
	func() {
		defer func() {
			if recover() == nil {
				t.Fatalf("expected panic on double rating")
			}
		}()
		RateStall(cross(cur), ticket, 1)
	}()

	if OrderCount() != 1 {
		t.Fatalf("expected 1 order, got %d", OrderCount())
	}
}
