package pactcore

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g16hfsxj5kc9pkg65vmvh4fla59k2eua2s8phdpa/bpsplit"
)

type Pact struct {
	ID      int
	Creator string
	Title   string
	Splits  []bpsplit.Split
	Active  bool
}

type Settlement struct {
	ID         int
	PactID     int
	RecordedBy string
	Amount     int64
	Remainder  int64
	Payouts    []bpsplit.Payout
}

type Store struct {
	nextPactID       int
	nextSettlementID int
	pacts            map[int]*Pact
	settlements      map[int]*Settlement
	pactSettlements  map[int][]int
}

func NewStore() *Store {
	return &Store{
		pacts:           map[int]*Pact{},
		settlements:     map[int]*Settlement{},
		pactSettlements: map[int][]int{},
	}
}

func (s *Store) CreatePact(creator string, title string, splits []bpsplit.Split) (int, error) {
	if strings.TrimSpace(creator) == "" {
		return 0, errors.New("creator required")
	}
	title = strings.TrimSpace(title)
	if title == "" {
		return 0, errors.New("title required")
	}
	if err := bpsplit.ValidateSplits(splits); err != nil {
		return 0, err
	}

	s.nextPactID++
	copied := []bpsplit.Split{}
	for _, sp := range splits {
		copied = append(copied, sp)
	}

	s.pacts[s.nextPactID] = &Pact{
		ID:      s.nextPactID,
		Creator: strings.TrimSpace(creator),
		Title:   title,
		Splits:  copied,
		Active:  true,
	}
	return s.nextPactID, nil
}

func (s *Store) SetPactActive(id int, active bool) error {
	p, ok := s.pacts[id]
	if !ok {
		return errors.New("pact not found")
	}
	p.Active = active
	return nil
}

func (s *Store) PreviewPayouts(id int, amount int64) ([]bpsplit.Payout, int64, error) {
	p, ok := s.pacts[id]
	if !ok {
		return nil, 0, errors.New("pact not found")
	}
	if amount <= 0 {
		return nil, 0, errors.New("amount must be positive")
	}
	return bpsplit.ComputePayouts(amount, p.Splits)
}

func (s *Store) RecordSettlement(pactID int, recordedBy string, amount int64) (int, error) {
	p, ok := s.pacts[pactID]
	if !ok {
		return 0, errors.New("pact not found")
	}
	if !p.Active {
		return 0, errors.New("pact is inactive")
	}
	if strings.TrimSpace(recordedBy) == "" {
		return 0, errors.New("recorder required")
	}
	if amount <= 0 {
		return 0, errors.New("amount must be positive")
	}

	computed, remainder, err := bpsplit.ComputePayouts(amount, p.Splits)
	if err != nil {
		return 0, err
	}

	s.nextSettlementID++
	copied := []bpsplit.Payout{}
	for _, py := range computed {
		copied = append(copied, py)
	}

	s.settlements[s.nextSettlementID] = &Settlement{
		ID:         s.nextSettlementID,
		PactID:     pactID,
		RecordedBy: strings.TrimSpace(recordedBy),
		Amount:     amount,
		Remainder:  remainder,
		Payouts:    copied,
	}
	s.pactSettlements[pactID] = append(s.pactSettlements[pactID], s.nextSettlementID)
	return s.nextSettlementID, nil
}

func (s *Store) GetPact(id int) (Pact, bool) {
	p, ok := s.pacts[id]
	if !ok {
		return Pact{}, false
	}
	return *p, true
}

func (s *Store) GetSettlement(id int) (Settlement, bool) {
	st, ok := s.settlements[id]
	if !ok {
		return Settlement{}, false
	}
	return *st, true
}

func (s *Store) Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	out := "# PactSplit\n\n"

	if clean == "" {
		if s.nextPactID == 0 {
			return out + "No pacts created yet.\n"
		}
		for id := 1; id <= s.nextPactID; id++ {
			p, ok := s.pacts[id]
			if !ok {
				continue
			}
			status := "inactive"
			if p.Active {
				status = "active"
			}
			idStr := strconv.Itoa(p.ID)
			out += "- [#" + idStr + " - " + p.Title + "](/pact/" + idStr + ") (" + status + ")\n"
		}
		return out
	}

	parts := strings.Split(clean, "/")
	if len(parts) == 2 && parts[0] == "pact" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || id <= 0 {
			return out + "Invalid pact id.\n"
		}
		p, ok := s.pacts[id]
		if !ok {
			return out + "Pact not found.\n"
		}
		status := "inactive"
		if p.Active {
			status = "active"
		}
		out += "## " + p.Title + "\n\n"
		out += "- Creator: `" + p.Creator + "`\n"
		out += "- Status: " + status + "\n"
		out += "- Splits: " + strconv.Itoa(len(p.Splits)) + "\n"
		out += "- Settlements: " + strconv.Itoa(len(s.pactSettlements[id])) + "\n"
		return out
	}

	if len(parts) == 2 && parts[0] == "settlement" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || id <= 0 {
			return out + "Invalid settlement id.\n"
		}
		st, ok := s.settlements[id]
		if !ok {
			return out + "Settlement not found.\n"
		}
		out += "## Settlement #" + strconv.Itoa(st.ID) + "\n\n"
		out += "- Pact ID: " + strconv.Itoa(st.PactID) + "\n"
		out += "- Recorded By: `" + st.RecordedBy + "`\n"
		out += "- Amount: " + strconv.Itoa(int(st.Amount)) + "\n"
		out += "- Remainder: " + strconv.Itoa(int(st.Remainder)) + "\n"
		return out
	}

	return out + "Not found: `" + clean + "`\n"
}
