package pactsplit

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g16hfsxj5kc9pkg65vmvh4fla59k2eua2s8phdpa/bpsplit"
)

type Pact struct {
	ID      int
	Creator address
	Title   string
	Splits  []bpsplit.Split
	Active  bool
}

type Settlement struct {
	ID         int
	PactID     int
	RecordedBy address
	Amount     int64
	Remainder  int64
	Payouts    []bpsplit.Payout
}

var (
	nextPactID       int
	nextSettlementID int
	pacts            = map[int]*Pact{}
	settlements      = map[int]*Settlement{}
	pactSettlements  = map[int][]int{}
)

var (
	ErrPactNotFound = errors.New("pact not found")
	ErrNotCreator   = errors.New("only the pact creator can do this")
	ErrInactive     = errors.New("pact is inactive")
	ErrTitle        = errors.New("title required")
	ErrAmount       = errors.New("amount must be positive")
)

// CreatePact registers a new pact. The creator is the direct caller.
func CreatePact(cur realm, title string, splits []bpsplit.Split) (int, error) {
	creator := runtime.PreviousRealm().Address()

	title = strings.TrimSpace(title)
	if title == "" {
		return 0, ErrTitle
	}
	if err := bpsplit.ValidateSplits(splits); err != nil {
		return 0, err
	}

	nextPactID++
	pacts[nextPactID] = &Pact{
		ID:      nextPactID,
		Creator: creator,
		Title:   title,
		Splits:  append([]bpsplit.Split(nil), splits...),
		Active:  true,
	}
	return nextPactID, nil
}

// SetPactActive enables or disables a pact. Creator only.
func SetPactActive(cur realm, id int, active bool) error {
	caller := runtime.PreviousRealm().Address()

	p, ok := pacts[id]
	if !ok {
		return ErrPactNotFound
	}
	if p.Creator != caller {
		return ErrNotCreator
	}
	p.Active = active
	return nil
}

// PreviewPayouts is read-only and changes no state.
func PreviewPayouts(id int, amount int64) ([]bpsplit.Payout, int64, error) {
	p, ok := pacts[id]
	if !ok {
		return nil, 0, ErrPactNotFound
	}
	if amount <= 0 {
		return nil, 0, ErrAmount
	}
	return bpsplit.ComputePayouts(amount, p.Splits)
}

// RecordSettlement records a settlement for a pact. Creator only.
func RecordSettlement(cur realm, pactID int, amount int64) (int, error) {
	caller := runtime.PreviousRealm().Address()

	p, ok := pacts[pactID]
	if !ok {
		return 0, ErrPactNotFound
	}
	if p.Creator != caller {
		return 0, ErrNotCreator
	}
	if !p.Active {
		return 0, ErrInactive
	}
	if amount <= 0 {
		return 0, ErrAmount
	}

	computed, remainder, err := bpsplit.ComputePayouts(amount, p.Splits)
	if err != nil {
		return 0, err
	}

	nextSettlementID++
	settlements[nextSettlementID] = &Settlement{
		ID:         nextSettlementID,
		PactID:     pactID,
		RecordedBy: caller,
		Amount:     amount,
		Remainder:  remainder,
		Payouts:    append([]bpsplit.Payout(nil), computed...),
	}
	pactSettlements[pactID] = append(pactSettlements[pactID], nextSettlementID)
	return nextSettlementID, nil
}

// GetPact returns a copy, so callers can't mutate realm state.
func GetPact(id int) (Pact, bool) {
	p, ok := pacts[id]
	if !ok {
		return Pact{}, false
	}
	c := *p
	c.Splits = append([]bpsplit.Split(nil), p.Splits...)
	return c, true
}

// GetSettlement returns a copy, so callers can't mutate realm state.
func GetSettlement(id int) (Settlement, bool) {
	s, ok := settlements[id]
	if !ok {
		return Settlement{}, false
	}
	c := *s
	c.Payouts = append([]bpsplit.Payout(nil), s.Payouts...)
	return c, true
}

func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	out := "# PactSplit\n\n"

	if clean == "" {
		if nextPactID == 0 {
			return out + "No pacts created yet.\n"
		}
		for id := 1; id <= nextPactID; id++ {
			p, ok := pacts[id]
			if !ok {
				continue
			}
			status := "inactive"
			if p.Active {
				status = "active"
			}
			out += "- #" + strconv.Itoa(p.ID) + " " + p.Title + " (" + status + ")\n"
		}
		return out
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 && parts[0] == "pact" {
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return out + "Invalid pact id.\n"
		}
		p, ok := pacts[id]
		if !ok {
			return out + "Pact not found.\n"
		}
		status := "inactive"
		if p.Active {
			status = "active"
		}
		out += "## " + p.Title + "\n\n"
		out += "- Creator: " + string(p.Creator) + "\n"
		out += "- Status: " + status + "\n"
		out += "- Splits: " + strconv.Itoa(len(p.Splits)) + "\n"
		out += "- Settlements: " + strconv.Itoa(len(pactSettlements[id])) + "\n"
		return out
	}

	return out + "Not found: `" + clean + "`\n"
}
