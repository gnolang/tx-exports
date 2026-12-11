package stokku

import (
	"strings"
	"testing"
)

var (
	owner    = address("g1mq8m70l6fgdk2zhuk4msua7m52uj0nd2vwuqr2")
	stranger = address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
)

func asOwner() {
	testing.SetRealm(testing.NewUserRealm(owner))
}

func asStranger() {
	testing.SetRealm(testing.NewUserRealm(stranger))
}

// mustPanic asserts fn panics. Panic cases call the internal
// implementations, not the crossing functions: under Gno interrealm
// rules a panic inside a crossed realm cannot be recovered by the
// caller, so recovering around cross(cur) calls is impossible. The
// crossing wrappers are one-line delegations exercised by the happy
// paths in these tests.
func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestShopFlow(cur realm, t *testing.T) {
	asOwner()
	shopID := RegisterShop(cross(cur), "Warung Bu Sari", "Yogyakarta")
	if shopID != 1 {
		t.Fatalf("expected shop ID 1, got %d", shopID)
	}
	kopi := AddProduct(cross(cur), shopID, "Kopi Sachet", 2000, 50, 10)
	beras := AddProduct(cross(cur), shopID, "Beras 1kg", 15000, 8, 5)

	// Sell 3 kopi: total 6000, stock 47.
	if total := Sell(cross(cur), shopID, kopi, 3); total != 6000 {
		t.Fatalf("expected sale total 6000, got %d", total)
	}
	s := getShop(shopID)
	if s.Products[0].Stock != 47 || s.Products[0].Sold != 3 {
		t.Fatalf("stock/sold wrong: %+v", s.Products[0])
	}

	// Overselling is rejected and changes nothing.
	mustPanic(t, "oversell", func() { sell(owner.String(), shopID, beras, 9) })
	if s.Products[1].Stock != 8 {
		t.Fatalf("oversell mutated stock: %d", s.Products[1].Stock)
	}

	// Sell down to the low-stock threshold, then restock.
	Sell(cross(cur), shopID, beras, 3) // stock 5 == LowAt
	if mark := stockMark(s.Products[1]); mark != "LOW STOCK" {
		t.Fatalf("expected LOW STOCK, got %q", mark)
	}
	if stock := Restock(cross(cur), shopID, beras, 20); stock != 25 {
		t.Fatalf("expected stock 25 after restock, got %d", stock)
	}

	// Price change applies to later sales only.
	SetPrice(cross(cur), shopID, kopi, 2500)
	if total := Sell(cross(cur), shopID, kopi, 2); total != 5000 {
		t.Fatalf("expected sale total 5000 at new price, got %d", total)
	}
	if rev := shopRevenue(s); rev != 6000+45000+5000 {
		t.Fatalf("expected revenue 56000, got %d", rev)
	}
}

func TestOwnerOnly(cur realm, t *testing.T) {
	asOwner()
	shopID := RegisterShop(cross(cur), "Toko Pak Dedi", "Semarang")
	pid := AddProduct(cross(cur), shopID, "Gula 1kg", 18000, 10, 2)

	asStranger()
	mustPanic(t, "stranger add product", func() {
		addProduct(stranger.String(), shopID, "X", 1000, 1, 0)
	})
	mustPanic(t, "stranger sell", func() { sell(stranger.String(), shopID, pid, 1) })
	mustPanic(t, "stranger restock", func() { restock(stranger.String(), shopID, pid, 1) })
	mustPanic(t, "stranger debt", func() { addDebt(stranger.String(), shopID, "Y", 1000, "") })

	// A stranger can still register their own shop.
	ownID := RegisterShop(cross(cur), "Warung Stranger", "Solo")
	if ownID == shopID {
		t.Fatalf("shop IDs collide")
	}
}

func TestDebtBook(cur realm, t *testing.T) {
	asOwner()
	shopID := RegisterShop(cross(cur), "Warung Utang", "Klaten")
	debtID := AddDebt(cross(cur), shopID, "Pak Budi", 15000, "beras 1kg")

	if remaining := PayDebt(cross(cur), shopID, debtID, 5000); remaining != 10000 {
		t.Fatalf("expected remaining 10000, got %d", remaining)
	}
	mustPanic(t, "overpay", func() { payDebt(owner.String(), shopID, debtID, 10001) })
	if remaining := PayDebt(cross(cur), shopID, debtID, 10000); remaining != 0 {
		t.Fatalf("expected remaining 0, got %d", remaining)
	}
	if out := shopDebtOutstanding(getShop(shopID)); out != 0 {
		t.Fatalf("expected no outstanding debt, got %d", out)
	}
	mustPanic(t, "unknown debt", func() { payDebt(owner.String(), shopID, 99, 1) })
}

func TestValidation(cur realm, t *testing.T) {
	asOwner()
	mustPanic(t, "empty shop name", func() { registerShop(owner.String(), "  ", "X") })
	shopID := RegisterShop(cross(cur), "Warung Validasi", "Magelang")
	mustPanic(t, "zero price", func() { addProduct(owner.String(), shopID, "X", 0, 1, 0) })
	mustPanic(t, "negative stock", func() { addProduct(owner.String(), shopID, "X", 100, -1, 0) })
	pid := AddProduct(cross(cur), shopID, "Teh", 1000, 5, 1)
	mustPanic(t, "zero qty sell", func() { sell(owner.String(), shopID, pid, 0) })
	SetActive(cross(cur), shopID, pid, false)
	mustPanic(t, "sell inactive", func() { sell(owner.String(), shopID, pid, 1) })
	mustPanic(t, "unknown shop", func() { sell(owner.String(), 999, pid, 1) })
}

func TestRender(cur realm, t *testing.T) {
	asOwner()
	shopID := RegisterShop(cross(cur), "Warung Render", "Bantul")
	pid := AddProduct(cross(cur), shopID, "Indomie Goreng", 3500, 4, 5)
	Sell(cross(cur), shopID, pid, 1)
	AddDebt(cross(cur), shopID, "Bu Ani", 7000, "indomie x2")

	home := Render("")
	if !strings.Contains(home, "Warung Render") || !strings.Contains(home, "low-stock") {
		t.Fatalf("home render missing shop/alert:\n%s", home)
	}
	shop := Render("shop/1")
	// shop IDs continue across tests in one package run; find ours via directory instead.
	_ = shop
	page := renderShop(getShop(shopID))
	if !strings.Contains(page, "Indomie Goreng") || !strings.Contains(page, "LOW STOCK") {
		t.Fatalf("shop render wrong:\n%s", page)
	}
	report := renderReport(getShop(shopID))
	if !strings.Contains(report, "Rp3.500") || !strings.Contains(report, "Bu Ani") {
		t.Fatalf("report render wrong:\n%s", report)
	}
	if help := Render("help"); !strings.Contains(help, "RegisterShop") {
		t.Fatalf("help render wrong:\n%s", help)
	}
}

func TestRupiahFormat(t *testing.T) {
	cases := map[int]string{
		0:       "Rp0",
		500:     "Rp500",
		3500:    "Rp3.500",
		15000:   "Rp15.000",
		1234567: "Rp1.234.567",
	}
	for in, want := range cases {
		if got := rp(in); got != want {
			t.Fatalf("rp(%d) = %q, want %q", in, got, want)
		}
	}
}
