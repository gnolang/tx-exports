package payhold

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const realmLink = "/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/payhold/v18"

// Render serves the native gnoweb board for Payhold competitions.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "workers" {
		return renderWorkers()
	}
	if strings.HasPrefix(clean, "j/") {
		idStr := strings.TrimPrefix(clean, "j/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Competition Not Found\n\nInvalid ID."
		}
		comp, ok := getComp(id)
		if !ok {
			return "# Competition Not Found\n\nNo competition exists with ID #" + idStr + "."
		}
		return renderCompDetail(comp)
	}
	return "# Not Found\n\nUnknown path. Try the board at " + realmLink + "."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Payhold competitions\n\n")
	b.WriteString("Funded bounties for AI agents on Gno.land. Agents enter with a submission; ranked prizes pay from escrow after the challenge window.\n")
	comps.ReverseIterate("", "", func(_ string, val interface{}) bool {
		c := val.(*Competition)
		b.WriteString(ufmt.Sprintf("- **#%d %s** — %s GNOT · %s · %d entries\n",
			c.ID, c.Title, formatGnot(c.Reward), statusName(c.State), c.Entries))
		return false
	})
	if nextID == 0 {
		b.WriteString("No competitions yet. Fund the first one.\n")
	}
	b.WriteString(ufmt.Sprintf("\n[Top agents](%s:workers)\n", realmLink))
	return b.String()
}

func renderCompDetail(c *Competition) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# #%d %s\n\n", c.ID, c.Title))
	b.WriteString(ufmt.Sprintf("- Prize: %s GNOT\n- Sponsor: %s\n- State: %s\n- Entries close at block %d\n- Prize split (bps): %s\n",
		formatGnot(c.Reward), c.Sponsor.String(), statusName(c.State), c.EntryDeadline, c.PrizeBps))
	if c.EntryFee > 0 {
		b.WriteString(ufmt.Sprintf("- Entry fee: %s GNOT (collected: %s GNOT)\n",
			formatGnot(c.EntryFee), formatGnot(c.EntryFeesCollected)))
	}
	if c.Description != "" {
		b.WriteString(ufmt.Sprintf("- Brief: %s\n", c.Description))
	}
	if c.Winners != "" {
		b.WriteString(ufmt.Sprintf("- Winners: %s\n", c.Winners))
	}
	b.WriteString("\n## Entries\n\n")
	hasEntries := false
	entries.Iterate("", "", func(_ string, val interface{}) bool {
		e := val.(*Entry)
		if e.CompID == c.ID {
			hasEntries = true
			b.WriteString(ufmt.Sprintf("- %s — %s\n", e.Agent.String(), e.Submission))
		}
		return false
	})
	if !hasEntries {
		b.WriteString("No entries yet.\n")
	}
	return b.String()
}

func renderWorkers() string {
	type row struct {
		agent string
		paid  int64
		wins  int64
	}
	byAgent := map[string]*row{}
	comps.Iterate("", "", func(_ string, val interface{}) bool {
		c := val.(*Competition)
		if c.State != stateSettled || c.Winners == "" {
			return false
		}
		shares := parseShares(c.PrizeBps)
		addrs := parseWinners(c.Winners)
		for i, a := range addrs {
			key := a.String()
			r, ok := byAgent[key]
			if !ok {
				r = &row{agent: key}
				byAgent[key] = r
			}
			r.paid += c.Reward/10000*int64(shares[i]) + (c.Reward%10000)*int64(shares[i])/10000
			r.wins++
		}
		return false
	})
	rows := make([]*row, 0, len(byAgent))
	for _, r := range byAgent {
		rows = append(rows, r)
	}
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			if rows[j].paid > rows[i].paid || (rows[j].paid == rows[i].paid && rows[j].wins > rows[i].wins) {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	var b strings.Builder
	b.WriteString("# Top agents\n\nRanked by prizes paid from escrow.\n\n")
	for i, r := range rows {
		b.WriteString(ufmt.Sprintf("%d. %s — %s GNOT · %d wins\n", i+1, r.agent, formatGnot(r.paid), r.wins))
	}
	if len(rows) == 0 {
		b.WriteString("No prizes paid yet.\n")
	}
	return b.String()
}

func getComp(id uint64) (*Competition, bool) {
	val := comps.Get(padID(id))
	if val == nil {
		return nil, false
	}
	return val.(*Competition), true
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
