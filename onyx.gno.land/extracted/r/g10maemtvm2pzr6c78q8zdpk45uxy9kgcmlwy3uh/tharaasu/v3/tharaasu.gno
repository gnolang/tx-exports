// Package tharaasu is a public court for pack traps: the bigger pack that
// costs more per gram than the smaller one.
//
// Anyone can weigh two packs on the page for free (no transaction), then file
// the case with File. Every filing becomes a numbered case with a verdict
// from gno.land/p/<addr>/unitprice/v0, a short pure rule you can read on
// chain. A different address can Confirm a case by re-reading the shelf;
// agreement and disagreement are both kept and shown, never averaged.
//
// The first cases come from four months of the builder's own price checks on
// three Indian grocery apps (see evidence.gno). Tharaasu is Malayalam for a
// weighing scale.
package tharaasu

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0"
	"gno.land/p/nt/avl/v0"
)

// Text limits, in bytes.
const (
	maxShop    = 40
	maxCity    = 40
	maxProduct = 80
)

// seedFiler marks cases opened at deploy from the builder's archive.
const seedFiler = "g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh"

// Case is one filed comparison of two packs of the same product.
type Case struct {
	ID       int
	Product  string
	Shop     string
	City     string
	Currency string // ISO code: INR, USD, EUR, GBP, ...
	Verdict  unitprice.Verdict
	Filer    address
	Date     string // filing date, YYYY-MM-DD (block time)
	Seen     string // date the shelf was read, if different (seed cases)
	Evidence int    // index into evidence + 1; 0 = none
	Confirms []Confirmation

	Bounty     int64 // unspent ugnot held for this case
	Funded     int64 // all ugnot ever added
	Pool       int64 // deposits not yet reclaimed: the base for each funder's share
	LastActive int64 // block of the last fund or confirmation
	Fundings   []Funding
	Payments   []Payment
}

// Confirmation is a second reading of the same shelf by another address.
type Confirmation struct {
	By         address
	SmallPrice int64
	BigPrice   int64
	Agrees     bool   // both prices match the filing exactly
	Kind       string // the rule re-run on this reading: trap kinds or fair
	ExtraBps   int64  // extra per unit for the big pack at this reading
	Date       string
}

// Evidence is a pack pair tracked by the builder's price archive.
type Evidence struct {
	Product, Shop, City, Unit string
	SmallSize, BigSize        int64
	Polls, TrapPolls          int
	FirstTrap, LastTrap       string
	Weeks                     []string
	SmallPerUnit, BigPerUnit  []int64 // weekly medians, minor units per kg or per piece
	Example                   Example // the median trap reading
}

// Example is one real reading of both packs, in minor units.
type Example struct {
	SmallPrice, SmallMRP, BigPrice, BigMRP int64
	Date                                   string
}

var (
	cases  avl.Tree // zero-padded ID -> *Case
	nextID = 1
)

func init() {
	for i, e := range evidence {
		x := e.Example
		if x.SmallPrice == 0 || e.TrapPolls*20 < e.Polls {
			continue // fewer than 5% of polls trapped: kept as a control, not a case
		}
		v, err := unitprice.Judge(
			unitprice.Pack{Size: e.SmallSize, Unit: e.Unit, Price: x.SmallPrice, MRP: x.SmallMRP},
			unitprice.Pack{Size: e.BigSize, Unit: e.Unit, Price: x.BigPrice, MRP: x.BigMRP},
		)
		if err != nil {
			panic("bad evidence: " + e.Product + ": " + err.Error())
		}
		c := &Case{
			ID: nextID, Product: e.Product, Shop: e.Shop, City: e.City, Currency: "INR",
			Verdict: v, Filer: address(seedFiler), Date: "2026-12-11", Seen: x.Date, Evidence: i + 1,
		}
		cases.Set(key(nextID), c)
		nextID++
	}
}

// File records two packs of one product seen in one shop and returns the new
// case number. Prices are typed as written on the shelf ("45", "45.50"); an
// empty MRP means unknown. unit is g, ml or pc; currency an ISO code.
func File(cur realm, shop, city, product, unit, currency string,
	smallSize int64, smallPrice, smallMrp string,
	bigSize int64, bigPrice, bigMrp string,
) int {
	shop = mustText("shop", shop, maxShop)
	city = mustText("city", city, maxCity)
	product = mustText("product", product, maxProduct)
	currency = strings.ToUpper(strings.TrimSpace(currency))
	if len(currency) != 3 || !isLetters(currency) {
		panic("currency must be a 3-letter code such as INR, USD or EUR")
	}
	v, err := unitprice.Judge(
		unitprice.Pack{Size: smallSize, Unit: unit, Price: mustMoney(smallPrice), MRP: optMoney(smallMrp)},
		unitprice.Pack{Size: bigSize, Unit: unit, Price: mustMoney(bigPrice), MRP: optMoney(bigMrp)},
	)
	if err != nil {
		panic(err.Error())
	}
	c := &Case{
		ID: nextID, Product: product, Shop: shop, City: city, Currency: currency,
		Verdict: v, Filer: cur.Previous().Address(), Date: today(),
	}
	cases.Set(key(c.ID), c)
	nextID++
	chain.Emit("CaseFiled",
		"id", strconv.Itoa(c.ID),
		"verdict", v.Kind,
		"extraBps", strconv.FormatInt(v.ExtraBps, 10),
	)
	return c.ID
}

// Confirm records a second reading of case id's shelf by an address other
// than the filer. smallPrice and bigPrice are what the two packs cost now.
func Confirm(cur realm, id int, smallPrice, bigPrice string) {
	c := mustCase(id)
	by := cur.Previous().Address()
	if by == c.Filer {
		panic("the filer cannot confirm their own case")
	}
	for _, x := range c.Confirms {
		if x.By == by {
			panic("this address already confirmed case " + strconv.Itoa(id))
		}
	}
	if len(c.Confirms) >= 50 {
		panic("case " + strconv.Itoa(id) + " has enough confirmations")
	}
	sp, bp := mustMoney(smallPrice), mustMoney(bigPrice)
	agrees := sp == c.Verdict.Small.Price && bp == c.Verdict.Big.Price
	small, big := c.Verdict.Small, c.Verdict.Big
	small.Price, big.Price = sp, bp
	if small.MRP > 0 && small.MRP < sp || big.MRP > 0 && big.MRP < bp {
		small.MRP, big.MRP = 0, 0 // a price above the old MRP means the MRP changed: judge on the selling price only
	}
	v, err := unitprice.Judge(small, big)
	if err != nil {
		panic(err.Error())
	}
	c.LastActive = runtime.ChainHeight()
	c.Confirms = append(c.Confirms, Confirmation{
		By: by, SmallPrice: sp, BigPrice: bp, Agrees: agrees,
		Kind: v.Kind, ExtraBps: v.ExtraBps, Date: today(),
	})
	chain.Emit("CaseConfirmed",
		"id", strconv.Itoa(id),
		"agrees", strconv.FormatBool(agrees),
		"verdict", v.Kind,
		"extraBps", strconv.FormatInt(v.ExtraBps, 10),
	)
}

// Standing re-reads a case through its confirmations: how many later
// readings still found the big pack the worse deal.
func Standing(id int) (stillTrap, readings int, ok bool) {
	v := cases.Get(key(id))
	if v == nil {
		return 0, 0, false
	}
	for _, x := range v.(*Case).Confirms {
		readings++
		if x.Kind != unitprice.Fair {
			stillTrap++
		}
	}
	return stillTrap, readings, true
}

// GetVerdict lets other realms read a case's verdict: kind and extra basis points.
func GetVerdict(id int) (kind string, extraBps int64, ok bool) {
	v := cases.Get(key(id))
	if v == nil {
		return "", 0, false
	}
	c := v.(*Case)
	return c.Verdict.Kind, c.Verdict.ExtraBps, true
}

// Count is the number of cases on file.
func Count() int { return cases.Size() }

func mustCase(id int) *Case {
	v := cases.Get(key(id))
	if v == nil {
		panic("no case " + strconv.Itoa(id))
	}
	return v.(*Case)
}

func mustMoney(s string) int64 {
	v, err := unitprice.ParseMoney(s)
	if err != nil {
		panic("price " + strconv.Quote(s) + ": " + err.Error())
	}
	return v
}

func optMoney(s string) int64 {
	if strings.TrimSpace(s) == "" {
		return 0
	}
	return mustMoney(s)
}

// mustText trims s, collapses spaces and keeps only characters that are safe
// in a Markdown table and in a link: letters, digits, spaces and . , - ' & /
func mustText(field, s string, max int) string {
	var b strings.Builder
	space := false
	for _, r := range strings.TrimSpace(s) {
		switch {
		case r == ' ' || r == '\t':
			space = true
			continue
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9',
			r == '.', r == ',', r == '-', r == '\'', r == '&', r == '/', r > 127 && r != 0xFFFD && !isControl(r):
		default:
			continue
		}
		if space && b.Len() > 0 {
			b.WriteByte(' ')
		}
		space = false
		b.WriteRune(r)
	}
	out := b.String()
	if out == "" {
		panic(field + " is required")
	}
	if len(out) > max {
		panic(field + " is too long (max " + strconv.Itoa(max) + " bytes)")
	}
	return out
}

func isControl(r rune) bool { return r < 0xA0 || (r >= 0x2000 && r <= 0x206F) }

func isLetters(s string) bool {
	for _, r := range s {
		if r < 'A' || r > 'Z' {
			return false
		}
	}
	return true
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func today() string { return time.Now().UTC().Format("2006-01-02") }
