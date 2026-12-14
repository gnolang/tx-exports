package pactsplit

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g16hfsxj5kc9pkg65vmvh4fla59k2eua2s8phdpa/bpsplit"
)

type SplitEntry struct {
	Recipient string
	Bps       int
}

type Pact struct {
	ID          int
	Title       string
	Creator     string
	Active      bool
	Splits      []SplitEntry
	Settlements []string
}

var (
	nextPactID      int
	pacts           = map[int]*Pact{}
	pactSettlements = map[int][]string{}
)

func callerAddress() string {
	addr := unsafe.PreviousRealm().Address()
	if addr.String() == "" {
		return ""
	}
	return addr.String()
}

func CreatePact(title string, recipients []string, bpsList []int64) int {
		splitInputs := make([]bpsplit.Split, len(recipients))
		for i := range recipients {
			splitInputs[i] = bpsplit.Split{Address: strings.TrimSpace(recipients[i]), Bps: int(bpsList[i])}
		}
		if err := bpsplit.ValidateSplits(splitInputs); err != nil { panic(err.Error()) }
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		panic("title is required")
	}
	if len(recipients) == 0 || len(recipients) != len(bpsList) {
		panic("recipients and bps must be non-empty and equal length")
	}

	nextPactID++
	id := nextPactID

	splits := make([]SplitEntry, len(recipients))
	for i := range recipients {
		splits[i] = SplitEntry{
			Recipient: strings.TrimSpace(recipients[i]),
			Bps: int(bpsList[i]),
		}
	}

	p := &Pact{
		ID:          id,
		Title:       cleanTitle,
		Creator:     callerAddress(),
		Active:      true,
		Splits:      splits,
		Settlements: []string{},
	}

	pacts[id] = p
	pactSettlements[id] = []string{}
	return id
}

func SetPactActive(id int, active bool) {
	p, ok := pacts[id]
	if !ok {
		panic("pact not found")
	}
	if callerAddress() != p.Creator {
		panic("only creator can update pact status")
	}
	p.Active = active
}

func RecordSettlement(id int, note string) {
	p, ok := pacts[id]
	if !ok {
		panic("pact not found")
	}
	if !p.Active {
		panic("pact is inactive")
	}
	_ = callerAddress()

	cleanNote := strings.TrimSpace(note)
	if cleanNote == "" {
		cleanNote = "settled"
	}

	pactSettlements[id] = append(pactSettlements[id], cleanNote)
	p.Settlements = pactSettlements[id]
}

func Render(path string) string {
	clean := strings.TrimSpace(path)
	if clean == "" {
		var out strings.Builder
		out.WriteString("# PactSplit\n\n")
		if nextPactID == 0 {
			out.WriteString("No pacts created yet.\n")
			return out.String()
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
			out.WriteString("## #" + strconv.Itoa(p.ID) + " " + p.Title + "\n")
			out.WriteString("- Creator: " + p.Creator + "\n")
			out.WriteString("- Status: " + status + "\n")
			out.WriteString("- Splits: " + strconv.Itoa(len(p.Splits)) + "\n")
			out.WriteString("- Settlements: " + strconv.Itoa(len(pactSettlements[id])) + "\n\n")
		}
		return out.String()
	}

	id, err := strconv.Atoi(clean)
	if err == nil {
		p, ok := pacts[id]
		if ok {
			status := "inactive"
			if p.Active {
				status = "active"
			}
			out := "## " + p.Title + "\n\n"
			out += "- Creator: " + p.Creator + "\n"
			out += "- Status: " + status + "\n"
			out += "- Splits: " + strconv.Itoa(len(p.Splits)) + "\n"
			out += "- Settlements: " + strconv.Itoa(len(pactSettlements[id])) + "\n"
			return out
		}
	}

	return "Not found: " + clean + "\n"
}
