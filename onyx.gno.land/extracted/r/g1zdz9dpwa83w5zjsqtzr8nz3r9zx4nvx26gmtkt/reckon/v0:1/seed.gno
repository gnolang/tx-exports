// Gallery models. They exist so a first-time visitor has something real to
// read and fork, and so the formula language is demonstrated instead of only
// described.
package reckon

import (
	"errors"
	"strconv"

	"gno.land/p/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/engine/v0"
)

func newExample(owner address, kind string, h int64) (int, error) {
	var title string
	switch kind {
	case "runway":
		title = "Runway: six months of burn"
	case "grant":
		title = "Grant budget: four lines"
	case "vesting":
		title = "Vesting: 12-month cliff, 24 months"
	default:
		return -1, errors.New(`unknown example; use "runway", "grant" or "vesting"`)
	}

	id, err := newSheet(owner, title, h)
	if err != nil {
		return -1, err
	}
	s, err := get(id)
	if err != nil {
		return -1, err
	}

	switch kind {
	case "runway":
		err = seedRunway(s.Book)
	case "grant":
		err = seedGrant(s.Book)
	case "vesting":
		err = seedVesting(s.Book)
	}
	if err != nil {
		// Never leave a half-seeded model in the index.
		sheets = sheets[:len(sheets)-1]
		nextID--
		return -1, err
	}
	s.Updated = h
	// Seeding sets each cell the same way SetCell does, so the write count
	// reflects them. A freshly filled model that reports "0 writes" reads like
	// an empty one in the index.
	s.Writes = s.Book.Len()
	return id, nil
}

func apply(bk *engine.Book, pairs [][2]string) error {
	for _, p := range pairs {
		if err := bk.Set(p[0], p[1]); err != nil {
			return err
		}
	}
	return nil
}

// seedRunway is a six-month cash plan. It uses AVG, ABS and IF, and the answer
// the reader wants ("months of runway") is a formula rather than a paragraph.
func seedRunway(bk *engine.Book) error {
	pairs := [][2]string{
		{"A1", "Month"}, {"B1", "Spend"}, {"C1", "Revenue"}, {"D1", "Net"}, {"E1", "Cash"},
		{"A2", "1"}, {"B2", "42000"}, {"C2", "8000"}, {"D2", "=C2-B2"}, {"E2", "=B9+D2"},
		{"A3", "2"}, {"B3", "42000"}, {"C3", "8500"}, {"D3", "=C3-B3"}, {"E3", "=E2+D3"},
		{"A4", "3"}, {"B4", "42000"}, {"C4", "9000"}, {"D4", "=C4-B4"}, {"E4", "=E3+D4"},
		{"A5", "4"}, {"B5", "42000"}, {"C5", "9500"}, {"D5", "=C5-B5"}, {"E5", "=E4+D5"},
		{"A6", "5"}, {"B6", "42000"}, {"C6", "10000"}, {"D6", "=C6-B6"}, {"E6", "=E5+D6"},
		{"A7", "6"}, {"B7", "45000"}, {"C7", "10500"}, {"D7", "=C7-B7"}, {"E7", "=E6+D7"},
		{"A9", "Opening cash"}, {"B9", "250000"},
		{"A10", "Average net"}, {"B10", "=AVG(D2:D7)"},
		{"A11", "Months of runway"}, {"B11", "=B9/ABS(B10)"},
		{"A12", "Cash after 6 months"}, {"B12", "=E7"},
		{"A13", "Shortfall in 6 months?"}, {"B13", "=IF(B12<0,1,0)"},
		{"A14", "Runway at least 6 months?"}, {"B14", "=IF(B11>=6,1,0)"},
	}
	return apply(bk, pairs)
}

// seedGrant is a four-line grant budget. The interesting cells are the totals
// and the flag: a reader can see whether the ask fits the budget without
// trusting a screenshot.
func seedGrant(bk *engine.Book) error {
	pairs := [][2]string{
		{"A1", "Line"}, {"B1", "Requested"}, {"C1", "Awarded"}, {"D1", "Unfunded"},
		{"A2", "Research"}, {"B2", "40000"}, {"C2", "32000"}, {"D2", "=B2-C2"},
		{"A3", "Tooling"}, {"B3", "12000"}, {"C3", "8000"}, {"D3", "=B3-C3"},
		{"A4", "Travel"}, {"B4", "9000"}, {"C4", "4000"}, {"D4", "=B4-C4"},
		{"A5", "Outreach"}, {"B5", "15000"}, {"C5", "11000"}, {"D5", "=B5-C5"},
		{"A6", "Total"}, {"B6", "=SUM(B2:B5)"}, {"C6", "=SUM(C2:C5)"}, {"D6", "=SUM(D2:D5)"},
		{"A8", "Budget"}, {"B8", "70000"},
		{"A9", "Remaining"}, {"B9", "=B8-C6"},
		{"A10", "Used percent"}, {"B10", "=C6*100/B8"},
		{"A11", "Ask fits budget?"}, {"B11", "=IF(B6<=B8,1,0)"},
		{"A12", "Requested over budget"}, {"B12", "=B6-B8"},
	}
	return apply(bk, pairs)
}

// seedVesting is a 24-month linear vest with a 12-month cliff: nothing is
// unlocked until month 12, when the first twelve months unlock at once
// (12 × the monthly rate), and one month unlocks each month after that. By
// month 24 the whole 240,000 grant is unlocked. The running total uses a
// growing range, so B3 through B26 is the whole schedule.
func seedVesting(bk *engine.Book) error {
	pairs := [][2]string{
		{"A1", "Month"}, {"B1", "Unlocked"}, {"C1", "Cumulative"}, {"D1", "Still locked"},
		{"E1", "Monthly rate"}, {"F1", "10000"},
		{"E2", "Cliff month"}, {"F2", "12"},
		{"E3", "Total grant"}, {"F3", "240000"},
	}
	if err := apply(bk, pairs); err != nil {
		return err
	}
	for i := 0; i < 24; i++ {
		row := 3 + i
		n := strconv.Itoa(row)
		month := strconv.Itoa(i + 1)
		rowPairs := [][2]string{
			{"A" + n, month},
			{"B" + n, "=IF(A" + n + "<F2,0,IF(A" + n + "=F2,F1*F2,F1))"},
			{"C" + n, "=SUM(B3:B" + n + ")"},
			{"D" + n, "=F3-C" + n},
		}
		if err := apply(bk, rowPairs); err != nil {
			return err
		}
	}
	return apply(bk, [][2]string{
		{"A28", "Unlocked by month 24"}, {"B28", "=C26"},
		{"A29", "Still locked at month 24"}, {"B29", "=D26"},
		{"A30", "Balanced?"}, {"B30", "=IF(C26+D26=F3,1,0)"},
	})
}
