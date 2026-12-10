package pactsplit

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
	ID        int
	PactID    int
	Recorded  string
	Amount    int64
	Remainder int64
	Payouts   []bpsplit.Payout
}

var (
	nextPactID       int
	nextSettlementID int
	pacts            map[int]*Pact
	settlements      map[int]*Settlement
	pactSettlements  map[int][]int
)

func ensureStore() {
	if pacts == nil {
		pacts = map[int]*Pact{}
	}
	if settlements == nil {
		settlements = map[int]*Settlement{}
	}
	if pactSettlements == nil {
		pactSettlements = map[int][]int{}
	}
}

func CreatePact(creator string, title string, splits []bpsplit.Split) (int, error) {
	ensureStore()
	if strings.TrimSpace(creator) == "" {
		return 0, errors.New("creator required")
	}
	if strings.TrimSpace(title) == "" {
		return 0, errors.New("title required")
	}
	if err := bpsplit.ValidateSplits(splits); err != nil {
		return 0, err
	}

	nextPactID++
	copied := []bpsplit.Split{}
	for _, s := range splits {
		copied = append(copied, s)
	}

	pacts[nextPactID] = &Pact{
		ID:      nextPactID,
		Creator: creator,
		Title:   title,
		Splits:  copied,
		Active:  true,
	}
	return nextPactID, nil
}

func SetPactActive(id int, active bool) error {
	ensureStore()
	p, ok := pacts[id]
	if !ok {
		return errors.New("pact not found")
	}
	p.Active = active
	return nil
}

func PreviewPayouts(id int, amount int64) ([]bpsplit.Payout, int64, error) {
	ensureStore()
	p, ok := pacts[id]
	if !ok {
		return nil, 0, errors.New("pact not found")
	}
	if amount <= 0 {
		return nil, 0, errors.New("amount must be positive")
	}
	return bpsplit.ComputePayouts(amount, p.Splits)
}

func RecordSettlement(pactID int, recordedBy string, amount int64) (int, error) {
	ensureStore()
	p, ok := pacts[pactID]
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

	nextSettlementID++
	copiedPayouts := []bpsplit.Payout{}
	for _, py := range computed {
		copiedPayouts = append(copiedPayouts, py)
	}

	settlements[nextSettlementID] = &Settlement{
		ID:        nextSettlementID,
		PactID:    pactID,
		Recorded:  recordedBy,
		Amount:    amount,
		Remainder: remainder,
		Payouts:   copiedPayouts,
	}
	pactSettlements[pactID] = append(pactSettlements[pactID], nextSettlementID)
	return nextSettlementID, nil
}
func GetPact(id int) (*Pact, bool) {
	ensureStore()
	p, ok := pacts[id]
	if !ok {
		return nil, false
	}
	return p, true
}

func GetSettlement(id int) (*Settlement, bool) {
	ensureStore()
	s, ok := settlements[id]
	if !ok {
		return nil, false
	}
	return s, true
}

func GetPactSettlements(pactID int) []*Settlement {
	ensureStore()
	ids := pactSettlements[pactID]
	out := []*Settlement{}
	for _, sid := range ids {
		if s, ok := settlements[sid]; ok {
			out = append(out, s)
		}
	}
	return out
}

func parseIDPath(path string, prefix string) (int, bool) {
	if !strings.HasPrefix(path, prefix) {
		return 0, false
	}
	raw := strings.TrimPrefix(path, prefix)
	if raw == "" {
		return 0, false
	}
	val, err := strconv.Atoi(raw)
	if err != nil || val <= 0 {
		return 0, false
	}
	return val, true
}

func renderPactDetail(p *Pact) string {
	status := "Active"
	if !p.Active {
		status = "Inactive"
	}
	idStr := strconv.Itoa(p.ID)
	out := "# Pact #" + idStr + " — " + p.Title + "\n\n"
	out += "- Status: " + status + "\n"
	out += "- Creator: `" + p.Creator + "`\n\n"
	out += "## Splits\n"
	for _, s := range p.Splits {
		out += "- `" + s.Address + "`: " + strconv.Itoa(int(s.Bps)) + " bps\n"
	}
	sList := GetPactSettlements(p.ID)
	out += "\n## Settlements (" + strconv.Itoa(len(sList)) + ")\n"
	if len(sList) == 0 {
		out += "No settlements recorded yet.\n"
		return out
	}
	for _, st := range sList {
		sidStr := strconv.Itoa(st.ID)
		out += "- Settlement #" + sidStr + ": amount `" + strconv.Itoa(int(st.Amount)) + "`, remainder `" + strconv.Itoa(int(st.Remainder)) + "` ([details](/settlement/" + sidStr + "))\n"
	}
	return out
}

func renderSettlementDetail(st *Settlement) string {
	idStr := strconv.Itoa(st.ID)
	pactStr := strconv.Itoa(st.PactID)
	out := "# Settlement #" + idStr + "\n\n"
	out += "- Pact: [#" + pactStr + "](/pact/" + pactStr + ")\n"
	out += "- Recorded by: `" + st.Recorded + "`\n"
	out += "- Total Amount: `" + strconv.Itoa(int(st.Amount)) + "`\n"
	out += "- Remainder: `" + strconv.Itoa(int(st.Remainder)) + "`\n\n"
	out += "## Payouts\n"
	for _, py := range st.Payouts {
		out += "- `" + py.Address + "` (" + strconv.Itoa(int(py.Bps)) + " bps): `" + strconv.Itoa(int(py.Amount)) + "`\n"
	}
	return out
}

func Render(path string) string {
	ensureStore()
	clean := strings.TrimSpace(path)
	if pid, ok := parseIDPath(clean, "/pact/"); ok {
		if p, exists := GetPact(pid); exists {
			return renderPactDetail(p)
		}
		return "# Pact Not Found\n\nNo pact found for ID `" + strconv.Itoa(pid) + "`.\n"
	}
	if sid, ok := parseIDPath(clean, "/settlement/"); ok {
		if st, exists := GetSettlement(sid); exists {
			return renderSettlementDetail(st)
		}
		return "# Settlement Not Found\n\nNo settlement found for ID `" + strconv.Itoa(sid) + "`.\n"
	}

	out := "# PactSplit\n\n"
	if nextPactID == 0 {
		out += "No pacts created yet.\n"
		return out
	}

	for id := 1; id <= nextPactID; id++ {
		p, ok := pacts[id]
		if !ok {
			continue
		}
		status := "Active"
		if !p.Active {
			status = "Inactive"
		}
		idStr := strconv.Itoa(p.ID)
		out += "## [#" + idStr + " — " + p.Title + "](/pact/" + idStr + ") (" + status + ")\n"
		out += "- Creator: `" + p.Creator + "`\n"
		for _, s := range p.Splits {
			out += "- `" + s.Address + "`: " + strconv.Itoa(int(s.Bps)) + " bps\n"
		}
		sList := GetPactSettlements(p.ID)
		out += "- Settlements: " + strconv.Itoa(len(sList)) + "\n\n"
	}
	return out
}
