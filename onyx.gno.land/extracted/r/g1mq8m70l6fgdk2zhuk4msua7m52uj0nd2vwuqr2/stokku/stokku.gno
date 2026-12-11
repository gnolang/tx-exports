// Package stokku implements StokKu, an on-chain inventory, point-of-sale
// and customer-debt ledger for small shops (warung / UMKM), built for the
// Gnome Tavern hackathon on Gno.land.
//
// A shop owner registers a shop, lists products with prices and stock,
// records sales at the till (stock decrements automatically), restocks,
// and tracks customer debts (utang) with partial repayments. Everything
// is public state: anyone can browse the shop directory, catalogs with
// live stock levels, low-stock alerts and sales reports through Render,
// while only the shop owner can mutate their shop.
//
// Prices and amounts are recorded in Indonesian rupiah units as plain
// integers. The realm never custodies coins; it is a transparent ledger,
// not a payment processor.
package stokku

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Product is one sellable item in a shop.
type Product struct {
	ID      int
	Name    string
	Price   int // rupiah
	Stock   int
	LowAt   int // low-stock alert threshold
	Sold    int // lifetime units sold
	Revenue int // lifetime revenue, rupiah
	Active  bool
}

// Sale is one recorded till transaction.
type Sale struct {
	ID        int
	ProductID int
	Qty       int
	Total     int // rupiah
	Height    int64
}

// Debt is one customer debt (utang) entry.
type Debt struct {
	ID       int
	Customer string
	Amount   int // original amount, rupiah
	Paid     int // repaid so far, rupiah
	Note     string
	Height   int64
}

// Shop is one registered small shop.
type Shop struct {
	ID       int
	Owner    string // g1 address of the owner
	Name     string
	City     string
	Products []*Product
	Sales    []*Sale
	Debts    []*Debt
}

var (
	shops     []*Shop
	nextShop  = 1
	totalSale int // lifetime recorded sales across all shops, rupiah
)

// ---------- helpers ----------

func caller(cur realm) string {
	return cur.Previous().Address().String()
}

func getShop(shopID int) *Shop {
	for _, s := range shops {
		if s.ID == shopID {
			return s
		}
	}
	panic("shop not found: " + strconv.Itoa(shopID))
}

func mustOwn(callerAddr string, s *Shop) {
	if callerAddr != s.Owner {
		panic("only the shop owner can do this")
	}
}

func getProduct(s *Shop, productID int) *Product {
	for _, p := range s.Products {
		if p.ID == productID {
			return p
		}
	}
	panic("product not found: " + strconv.Itoa(productID))
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("value must not be empty")
	}
	if len(s) > max {
		panic("value too long")
	}
	return s
}

// ---------- crossing functions (owner actions) ----------

// RegisterShop creates a shop owned by the caller and returns its ID.
func RegisterShop(cur realm, name, city string) int {
	return registerShop(caller(cur), name, city)
}

func registerShop(callerAddr string, name, city string) int {
	s := &Shop{
		ID:    nextShop,
		Owner: callerAddr,
		Name:  clean(name, 60),
		City:  clean(city, 60),
	}
	nextShop++
	shops = append(shops, s)
	return s.ID
}

// AddProduct lists a new product in the caller's shop and returns its ID.
// price is in rupiah, stock is the opening stock, lowAt is the stock
// level at or below which the product shows a low-stock alert.
func AddProduct(cur realm, shopID int, name string, price, stock, lowAt int) int {
	return addProduct(caller(cur), shopID, name, price, stock, lowAt)
}

func addProduct(callerAddr string, shopID int, name string, price, stock, lowAt int) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if price <= 0 {
		panic("price must be positive")
	}
	if stock < 0 || lowAt < 0 {
		panic("stock and lowAt must not be negative")
	}
	p := &Product{
		ID:     len(s.Products) + 1,
		Name:   clean(name, 80),
		Price:  price,
		Stock:  stock,
		LowAt:  lowAt,
		Active: true,
	}
	s.Products = append(s.Products, p)
	return p.ID
}

// Restock adds qty units to a product's stock and returns the new stock.
func Restock(cur realm, shopID, productID, qty int) int {
	return restock(caller(cur), shopID, productID, qty)
}

func restock(callerAddr string, shopID, productID, qty int) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if qty <= 0 {
		panic("qty must be positive")
	}
	p := getProduct(s, productID)
	p.Stock += qty
	return p.Stock
}

// SetPrice changes a product's price and returns the new price.
func SetPrice(cur realm, shopID, productID, price int) int {
	return setPrice(caller(cur), shopID, productID, price)
}

func setPrice(callerAddr string, shopID, productID, price int) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if price <= 0 {
		panic("price must be positive")
	}
	p := getProduct(s, productID)
	p.Price = price
	return p.Price
}

// SetActive hides or re-lists a product. Inactive products cannot be sold.
func SetActive(cur realm, shopID, productID int, active bool) bool {
	return setActive(caller(cur), shopID, productID, active)
}

func setActive(callerAddr string, shopID, productID int, active bool) bool {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	p := getProduct(s, productID)
	p.Active = active
	return p.Active
}

// Sell records a till sale: stock decrements, revenue accrues, and the
// sale is appended to the shop's public ledger. Returns the sale total
// in rupiah. Panics if the product is inactive or stock is insufficient,
// so a sale can never oversell inventory.
func Sell(cur realm, shopID, productID, qty int) int {
	return sell(caller(cur), shopID, productID, qty)
}

func sell(callerAddr string, shopID, productID, qty int) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if qty <= 0 {
		panic("qty must be positive")
	}
	p := getProduct(s, productID)
	if !p.Active {
		panic("product is inactive")
	}
	if qty > p.Stock {
		panic("insufficient stock: have " + strconv.Itoa(p.Stock) +
			", tried to sell " + strconv.Itoa(qty))
	}
	total := qty * p.Price
	p.Stock -= qty
	p.Sold += qty
	p.Revenue += total
	s.Sales = append(s.Sales, &Sale{
		ID:        len(s.Sales) + 1,
		ProductID: productID,
		Qty:       qty,
		Total:     total,
		Height:    runtime.ChainHeight(),
	})
	totalSale += total
	return total
}

// AddDebt records a customer debt (utang) and returns its ID.
func AddDebt(cur realm, shopID int, customer string, amount int, note string) int {
	return addDebt(caller(cur), shopID, customer, amount, note)
}

func addDebt(callerAddr string, shopID int, customer string, amount int, note string) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(note) > 120 {
		panic("note too long")
	}
	d := &Debt{
		ID:       len(s.Debts) + 1,
		Customer: clean(customer, 60),
		Amount:   amount,
		Note:     strings.TrimSpace(note),
		Height:   runtime.ChainHeight(),
	}
	s.Debts = append(s.Debts, d)
	return d.ID
}

// PayDebt records a (possibly partial) repayment and returns the
// remaining balance. Overpayment is rejected.
func PayDebt(cur realm, shopID, debtID, amount int) int {
	return payDebt(caller(cur), shopID, debtID, amount)
}

func payDebt(callerAddr string, shopID, debtID, amount int) int {
	s := getShop(shopID)
	mustOwn(callerAddr, s)
	if amount <= 0 {
		panic("amount must be positive")
	}
	for _, d := range s.Debts {
		if d.ID == debtID {
			remaining := d.Amount - d.Paid
			if amount > remaining {
				panic("overpayment: remaining is " + strconv.Itoa(remaining))
			}
			d.Paid += amount
			return d.Amount - d.Paid
		}
	}
	panic("debt not found: " + strconv.Itoa(debtID))
}

// ---------- read helpers ----------

func shopRevenue(s *Shop) int {
	total := 0
	for _, sale := range s.Sales {
		total += sale.Total
	}
	return total
}

func shopDebtOutstanding(s *Shop) int {
	total := 0
	for _, d := range s.Debts {
		total += d.Amount - d.Paid
	}
	return total
}

func rp(n int) string {
	// Format rupiah with thousand separators: 12500 -> "Rp12.500".
	neg := n < 0
	if neg {
		n = -n
	}
	digits := strconv.Itoa(n)
	var parts []string
	for len(digits) > 3 {
		parts = append([]string{digits[len(digits)-3:]}, parts...)
		digits = digits[:len(digits)-3]
	}
	parts = append([]string{digits}, parts...)
	out := "Rp" + strings.Join(parts, ".")
	if neg {
		return "-" + out
	}
	return out
}

func stockMark(p *Product) string {
	if !p.Active {
		return "inactive"
	}
	if p.Stock == 0 {
		return "OUT OF STOCK"
	}
	if p.Stock <= p.LowAt {
		return "LOW STOCK"
	}
	return "ok"
}

// ---------- Render ----------

// Render serves the public shop directory and per-shop pages:
//   - ""              directory of all shops
//   - "shop/<id>"     catalog with live stock and low-stock alerts
//   - "shop/<id>/report" sales report, best sellers, outstanding debts
//   - "help"          how to use StokKu with gnokey
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "shop/"):
		rest := strings.TrimPrefix(path, "shop/")
		report := strings.HasSuffix(rest, "/report")
		rest = strings.TrimSuffix(rest, "/report")
		id, err := strconv.Atoi(rest)
		if err != nil {
			return "# StokKu\n\nUnknown shop: " + path + "\n"
		}
		for _, s := range shops {
			if s.ID == id {
				if report {
					return renderReport(s)
				}
				return renderShop(s)
			}
		}
		return "# StokKu\n\nShop " + rest + " not found yet. Register one with `RegisterShop`.\n"
	default:
		return "# StokKu\n\nUnknown page: " + path + "\n\n[Directory](:) · [Help](:help)\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# StokKu — small-shop inventory, till & debt ledger on Gno.land\n\n")
	b.WriteString("StokKu brings the paper notebook of an Indonesian warung on-chain: " +
		"live stock levels, till sales that can never oversell, low-stock alerts, " +
		"and a customer debt book (utang) with partial repayments. " +
		"Only the shop owner can change their shop; everyone can audit the ledger.\n\n")
	b.WriteString("**Shops:** " + strconv.Itoa(len(shops)) +
		" · **Lifetime recorded sales:** " + rp(totalSale) + "\n\n")
	if len(shops) == 0 {
		b.WriteString("No shops yet. Be the first: call `RegisterShop(name, city)` from the Actions tab.\n")
	}
	for _, s := range shops {
		low := 0
		for _, p := range s.Products {
			if p.Active && p.Stock <= p.LowAt {
				low++
			}
		}
		b.WriteString("- [shop/" + strconv.Itoa(s.ID) + "](:shop/" + strconv.Itoa(s.ID) + ") **" +
			s.Name + "** (" + s.City + ") — " + strconv.Itoa(len(s.Products)) + " products, " +
			strconv.Itoa(len(s.Sales)) + " sales, revenue " + rp(shopRevenue(s)))
		if low > 0 {
			b.WriteString(", **" + strconv.Itoa(low) + " low-stock alert(s)**")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n[How to use StokKu](:help)\n")
	return b.String()
}

func renderShop(s *Shop) string {
	var b strings.Builder
	b.WriteString("# " + s.Name + " — " + s.City + "\n\n")
	b.WriteString("Owner: `" + s.Owner + "` · [Sales report](:shop/" + strconv.Itoa(s.ID) +
		"/report) · [Directory](:)\n\n")
	b.WriteString("## Catalog & live stock\n\n")
	if len(s.Products) == 0 {
		b.WriteString("No products yet. The owner can add one with `AddProduct`.\n")
	} else {
		b.WriteString("| # | Product | Price | Stock | Status | Sold |\n")
		b.WriteString("|---|---------|-------|-------|--------|------|\n")
		for _, p := range s.Products {
			b.WriteString("| " + strconv.Itoa(p.ID) + " | " + p.Name + " | " + rp(p.Price) +
				" | " + strconv.Itoa(p.Stock) + " | " + stockMark(p) + " | " +
				strconv.Itoa(p.Sold) + " |\n")
		}
	}
	alerts := 0
	for _, p := range s.Products {
		if p.Active && p.Stock <= p.LowAt {
			if alerts == 0 {
				b.WriteString("\n## Low-stock alerts\n\n")
			}
			alerts++
			b.WriteString("- **" + p.Name + "**: " + strconv.Itoa(p.Stock) +
				" left (alert at " + strconv.Itoa(p.LowAt) + ") — time to restock\n")
		}
	}
	return b.String()
}

func renderReport(s *Shop) string {
	var b strings.Builder
	b.WriteString("# " + s.Name + " — sales report\n\n")
	b.WriteString("[Catalog](:shop/" + strconv.Itoa(s.ID) + ") · [Directory](:)\n\n")
	b.WriteString("- **Revenue:** " + rp(shopRevenue(s)) + " from " +
		strconv.Itoa(len(s.Sales)) + " sale(s)\n")
	b.WriteString("- **Outstanding customer debt:** " + rp(shopDebtOutstanding(s)) + "\n\n")

	b.WriteString("## Best sellers\n\n")
	// Simple selection of top products by units sold (catalogs are small).
	ranked := make([]*Product, len(s.Products))
	copy(ranked, s.Products)
	for i := 0; i < len(ranked); i++ {
		for j := i + 1; j < len(ranked); j++ {
			if ranked[j].Sold > ranked[i].Sold {
				ranked[i], ranked[j] = ranked[j], ranked[i]
			}
		}
	}
	shown := 0
	for _, p := range ranked {
		if p.Sold == 0 || shown >= 5 {
			continue
		}
		shown++
		b.WriteString(strconv.Itoa(shown) + ". **" + p.Name + "** — " +
			strconv.Itoa(p.Sold) + " sold, " + rp(p.Revenue) + "\n")
	}
	if shown == 0 {
		b.WriteString("No sales recorded yet.\n")
	}

	b.WriteString("\n## Recent sales\n\n")
	if len(s.Sales) == 0 {
		b.WriteString("No sales recorded yet.\n")
	} else {
		b.WriteString("| # | Product | Qty | Total | Block |\n")
		b.WriteString("|---|---------|-----|-------|-------|\n")
		start := 0
		if len(s.Sales) > 10 {
			start = len(s.Sales) - 10
		}
		for _, sale := range s.Sales[start:] {
			name := "?"
			for _, p := range s.Products {
				if p.ID == sale.ProductID {
					name = p.Name
				}
			}
			b.WriteString("| " + strconv.Itoa(sale.ID) + " | " + name + " | " +
				strconv.Itoa(sale.Qty) + " | " + rp(sale.Total) + " | " +
				strconv.FormatInt(sale.Height, 10) + " |\n")
		}
	}

	b.WriteString("\n## Customer debt book (utang)\n\n")
	if len(s.Debts) == 0 {
		b.WriteString("No debts recorded.\n")
	} else {
		b.WriteString("| # | Customer | Debt | Paid | Remaining | Note |\n")
		b.WriteString("|---|----------|------|------|-----------|------|\n")
		for _, d := range s.Debts {
			b.WriteString("| " + strconv.Itoa(d.ID) + " | " + d.Customer + " | " +
				rp(d.Amount) + " | " + rp(d.Paid) + " | " + rp(d.Amount-d.Paid) +
				" | " + d.Note + " |\n")
		}
	}
	return b.String()
}

func renderHelp() string {
	return "# How to use StokKu\n\n" +
		"Every action is a crossing function call. From the **Actions** tab of this " +
		"realm page you can call them with a connected wallet, or use `gnokey`:\n\n" +
		"1. `RegisterShop(\"Warung Bu Sari\", \"Yogyakarta\")` — creates your shop, returns its ID.\n" +
		"2. `AddProduct(shopID, \"Kopi Sachet\", 2000, 50, 10)` — price in rupiah, opening stock 50, low-stock alert at 10.\n" +
		"3. `Sell(shopID, productID, 3)` — record a till sale; stock decrements and overselling is rejected.\n" +
		"4. `Restock(shopID, productID, 24)` — add stock after a supplier run.\n" +
		"5. `AddDebt(shopID, \"Pak Budi\", 15000, \"beras 1kg\")` and `PayDebt(shopID, debtID, 5000)` — the utang book, partial repayments welcome.\n\n" +
		"Only the address that registered a shop can change it. Prices are recorded " +
		"in rupiah as a transparent ledger; StokKu never custodies coins.\n\n" +
		"[Directory](:)\n"
}
