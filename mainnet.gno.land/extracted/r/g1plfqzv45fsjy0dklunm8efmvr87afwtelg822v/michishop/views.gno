package michishop

import (
	"strconv"
	"strings"

	"gno.land/r/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michihack"
)

// shop is this realm's own address, learned when it goes live.
var shop address

func init(cur realm) { shop = cur.Address() }

// Address is who needs the permission to move a cat that goes on sale.
func Address() string { return shop.String() }

// GetOffers lists up to count offers that can be bought now, as JSON, looking
// at the cats from an id on. next is where to continue, or -1 at the end.
func GetOffers(from, count int) string {
	if count < 1 || count > 100 {
		count = 100
	}
	if from < 0 {
		from = 0
	}
	out, n, seen, next := []string{}, 0, 0, -1
	offers.Iterate(key(from), "", func(_ string, v any) bool {
		o := v.(*offer)
		if n == count || seen == 300 {
			next = o.catID
			return true
		}
		seen++
		if o.good(shop) {
			n++
			out = append(out, `{"cat":`+michihack.GetCat(o.catID)+`,"price":`+strconv.FormatInt(o.price, 10)+`,"ends":`+strconv.FormatInt(o.ends, 10)+`}`)
		}
		return false
	})
	return `{"offers":[` + strings.Join(out, ",") + `],"next":` + strconv.Itoa(next) + `}`
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Michi Shop\n\nSecond-hand alien cats from [Michi Hack](/r/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michihack). They are looks only: no cat votes or wins more than another.\n\n")
	n, seen := 0, 0
	offers.Iterate("", "", func(_ string, v any) bool {
		o := v.(*offer)
		if o.good(shop) {
			id := strconv.Itoa(o.catID)
			b.WriteString("- [Cat " + id + "](/r/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michihack:cat/" + id + "): " + strconv.FormatInt(o.price, 10) + denom + "\n")
			n++
		}
		seen++
		return n == 50 || seen == 300
	})
	if n == 0 {
		b.WriteString("Nobody wants to part with their cat today.\n")
	}
	return b.String()
}
