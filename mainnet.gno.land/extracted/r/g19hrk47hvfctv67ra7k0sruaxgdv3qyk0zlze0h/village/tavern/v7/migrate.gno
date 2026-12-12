package tavern

// migrate.gno moves the village over from the previous realm (v6). Gno realms
// cannot be changed once deployed, so v7 starts empty and the deployer copies every v6
// lot in with Import, funding the deposits, then calls Seal. Until Seal the
// village is closed to players; after it, Import is gone for good.

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Admin deployed this realm and is the only address that may import lots.
const Admin address = "g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h"

// sealed is false until the migration is finished. Players can only act
// once it is true, and Import can only run while it is false.
var sealed bool

// importedLot is one lot from the previous realm, parsed and checked, not yet placed.
type importedLot struct {
	i        int
	owner    address
	price    int64
	deposit  int64
	paidFor  int64
	taxPaid  int64
	acquired int64
	sales    int
	tends    int
	lastTend int64
	emoji    string
	label    string
	tendDay  int64 // care counts; zero when the old realm did not keep them
	tendCur  int64
	tendPrev int64
}

// parseLots reads the import format: lots separated by ";", each with 13 or 16
// fields separated by ",":
//
//	x,y,owner,price,deposit,paidFor,taxPaid,acquired,sales,tends,lastTend,emoji,label[,tendDay,tendCur,tendPrev]
//
// emoji is an index into Palette, so the data is plain ASCII. Labels can never
// hold "," or ";" (sanitizeLabel allows neither).
func parseLots(data string) ([]importedLot, error) {
	var out []importedLot
	seen := map[int]bool{}
	for n, rec := range strings.Split(strings.TrimSpace(data), ";") {
		rec = strings.TrimSpace(rec)
		if rec == "" {
			continue
		}
		f := strings.Split(rec, ",")
		if len(f) != 13 && len(f) != 16 {
			return nil, errors.New(ufmt.Sprintf("lot %d: want 13 or 16 fields, got %d", n+1, len(f)))
		}
		var care [3]int64
		if len(f) == 16 {
			for k := 0; k < 3; k++ {
				v, err := strconv.ParseInt(f[13+k], 10, 64)
				if err != nil || v < 0 {
					return nil, errors.New(ufmt.Sprintf("lot %d: field %d is not a whole number", n+1, 14+k))
				}
				care[k] = v
			}
		}
		var nums [12]int64
		for k := 0; k < 12; k++ {
			if k == 2 {
				continue
			}
			v, err := strconv.ParseInt(f[k], 10, 64)
			if err != nil || v < 0 {
				return nil, errors.New(ufmt.Sprintf("lot %d: field %d is not a whole number", n+1, k+1))
			}
			nums[k] = v
		}
		i, err := index(int(nums[0]), int(nums[1]))
		if err != nil {
			return nil, errors.New(ufmt.Sprintf("lot %d: %s", n+1, err.Error()))
		}
		if seen[i] {
			return nil, errors.New(ufmt.Sprintf("lot %d: (%d,%d) appears twice", n+1, nums[0], nums[1]))
		}
		seen[i] = true
		owner := address(f[2])
		if !owner.IsValid() {
			return nil, errors.New(ufmt.Sprintf("lot %d: %q is not an address", n+1, f[2]))
		}
		if err := checkPrice(nums[3]); err != nil {
			return nil, errors.New(ufmt.Sprintf("lot %d: %s", n+1, err.Error()))
		}
		if nums[4] <= 0 {
			return nil, errors.New(ufmt.Sprintf("lot %d: deposit must be above zero", n+1))
		}
		if nums[11] >= int64(len(Palette)) {
			return nil, errors.New(ufmt.Sprintf("lot %d: emoji is not in the palette", n+1))
		}
		out = append(out, importedLot{
			i: i, owner: owner, price: nums[3], deposit: nums[4], paidFor: nums[5], taxPaid: nums[6],
			acquired: nums[7], sales: int(nums[8]), tends: int(nums[9]), lastTend: nums[10],
			emoji: Palette[nums[11]], label: sanitizeLabel(f[12]),
			tendDay: care[0], tendCur: care[1], tendPrev: care[2],
		})
	}
	if len(out) == 0 {
		return nil, errors.New("no lots to import")
	}
	return out, nil
}

// importLots places lots in the current world. The coins sent must equal the
// deposits exactly, so the realm holds what it owes. Tax starts at height h;
// imported lots start with no dividends owed. Nothing changes if any lot fails.
func importLots(caller address, data string, sent, h int64) (int, error) {
	if caller != Admin {
		return 0, errors.New("only the deployer can import lots")
	}
	if sealed {
		return 0, errors.New("the migration is sealed: no more imports")
	}
	lots, err := parseLots(data)
	if err != nil {
		return 0, err
	}
	var total int64
	newHolders := map[string]bool{}
	for _, l := range lots {
		if wd.plots[l.i] != nil {
			return 0, errors.New(ufmt.Sprintf("(%d,%d) already has an owner", l.i%Size, l.i/Size))
		}
		if s := seatOf(l.owner); s >= 0 && s != worldIndex(wd) {
			return 0, errors.New(ufmt.Sprintf("%s already holds lots in world %d", l.owner.String(), s+1))
		}
		if countOf(wd.lotsOf, l.owner) == 0 {
			newHolders[l.owner.String()] = true
		}
		total += l.deposit
	}
	if wd.holders+len(newHolders) > MaxHolders {
		return 0, errors.New(ufmt.Sprintf("a world seats %d holders", MaxHolders))
	}
	if sent != total {
		return 0, errors.New(ufmt.Sprintf("send exactly the deposits: %d ugnot, not %d", total, sent))
	}
	settleAll(h)
	for _, l := range lots {
		placePlot(l.i, &Plot{
			Owner: l.owner, Price: l.price, Deposit: l.deposit, LastHeight: h,
			PaidFor: l.paidFor, TaxPaid: l.taxPaid,
			Acquired: l.acquired, Sales: l.sales, Emoji: l.emoji, Label: l.label,
			Tends: l.tends, LastTend: l.lastTend,
			TendDay: l.tendDay, TendCur: l.tendCur, TendPrev: l.tendPrev, LastCare: l.lastTend,
		}, h)
		wd.totalTends += l.tends
		addCount(tendsBy, l.owner, l.tends)
		gainLot(l.owner)
	}
	logf("🚚 %d lots moved in from the old village", len(lots))
	return len(lots), nil
}

func seal(caller address) error {
	if caller != Admin {
		return errors.New("only the deployer can seal the migration")
	}
	if sealed {
		return errors.New("already sealed")
	}
	sealed = true
	logf("🔓 the village is open")
	return nil
}

func requireOpen() {
	if !sealed {
		panic("the village is moving in from the old realm: back in a few minutes")
	}
}

// historyImported is set once ImportHistory has run, so it can run only once.
var historyImported bool

// importHistory carries the old villages' lifetime record into the current
// world, so the realm itself reports the village's whole history. It moves no
// coins and changes no lot or dividend: it only adds to counters that are for
// show. The format is a header record, then one record per player, all
// separated by ";":
//
//	txCount,totalTax,totalFees,totalVolume,totalSales,totalTends
//	address,earned,tends
//
// Tends here are the ones the imported lots do not already carry (Import
// counts those), so nothing is counted twice.
func importHistory(caller address, data string) (int, error) {
	if caller != Admin {
		return 0, errors.New("only the deployer can import history")
	}
	if sealed {
		return 0, errors.New("the migration is sealed: no more imports")
	}
	if historyImported {
		return 0, errors.New("history was already imported")
	}
	recs := strings.Split(strings.TrimSpace(data), ";")
	head, err := wholeNumbers(recs[0], 6, "header")
	if err != nil {
		return 0, err
	}
	type entry struct {
		addr   address
		earned int64
		tends  int
	}
	var players []entry
	for n, rec := range recs[1:] {
		rec = strings.TrimSpace(rec)
		if rec == "" {
			continue
		}
		f := strings.Split(rec, ",")
		if len(f) != 3 {
			return 0, errors.New(ufmt.Sprintf("player %d: want 3 fields, got %d", n+1, len(f)))
		}
		a := address(f[0])
		if !a.IsValid() {
			return 0, errors.New(ufmt.Sprintf("player %d: %q is not an address", n+1, f[0]))
		}
		nums, err := wholeNumbers(f[1]+","+f[2], 2, ufmt.Sprintf("player %d", n+1))
		if err != nil {
			return 0, err
		}
		players = append(players, entry{a, nums[0], int(nums[1])})
	}
	wd.txCount += int(head[0])
	wd.totalTax += head[1]
	wd.totalFees += head[2]
	wd.totalVolume += head[3]
	wd.totalSales += int(head[4])
	wd.totalTends += int(head[5])
	for _, p := range players {
		addTo(wd.earned, p.addr, p.earned)
		if p.tends > 0 {
			addCount(tendsBy, p.addr, p.tends)
		}
	}
	historyImported = true
	logf("📜 the village's history moved in: %d past transactions", head[0])
	return len(players), nil
}

// wholeNumbers parses want comma-separated non-negative integers.
func wholeNumbers(rec string, want int, what string) ([]int64, error) {
	f := strings.Split(strings.TrimSpace(rec), ",")
	if len(f) != want {
		return nil, errors.New(ufmt.Sprintf("%s: want %d numbers, got %d", what, want, len(f)))
	}
	out := make([]int64, want)
	for k, s := range f {
		v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
		if err != nil || v < 0 {
			return nil, errors.New(ufmt.Sprintf("%s: field %d is not a whole number", what, k+1))
		}
		out[k] = v
	}
	return out, nil
}
