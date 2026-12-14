package breakit

import (
	"strconv"
	"strings"

	"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/rule"
)

func bountyJSON(b *bounty) string {
	var sb strings.Builder
	sb.WriteString("{\"id\":" + utoa(b.id))
	sb.WriteString(",\"title\":" + rule.JSONString(b.title))
	sb.WriteString(",\"rule\":" + rule.JSONString(b.ruleText))
	sb.WriteString(",\"sourceRef\":" + rule.JSONString(b.sourceRef))
	sb.WriteString(",\"registrar\":" + rule.JSONString(b.registrar))
	sb.WriteString(",\"status\":" + rule.JSONString(b.status))
	sb.WriteString(",\"pot\":" + itoa(b.pot))
	sb.WriteString(",\"funders\":" + strconv.Itoa(b.contributions.Size()))
	sb.WriteString(",\"openSeals\":" + strconv.Itoa(b.sealCount))
	sb.WriteString(",\"held\":" + strconv.Itoa(b.heldCount))
	sb.WriteString(",\"crashCounts\":" + strconv.FormatBool(b.crashCounts))
	sb.WriteString(",\"maxInput\":" + strconv.Itoa(b.maxInput))
	sb.WriteString(",\"noticeBlocks\":" + itoa(b.noticeBlocks))
	sb.WriteString(",\"createdHeight\":" + itoa(b.createdHeight))
	sb.WriteString(",\"settleAt\":" + itoa(b.settleAt))
	if b.provisional != nil {
		sb.WriteString(",\"provisional\":" + findingJSON(b.provisional))
	}
	if b.winner != nil {
		sb.WriteString(",\"winner\":" + findingJSON(b.winner))
		sb.WriteString(",\"paid\":" + itoa(b.paid) + ",\"paidHeight\":" + itoa(b.paidHeight))
	}
	sb.WriteString("}")
	return sb.String()
}

func findingJSON(f *finding) string {
	return "{\"hunter\":" + rule.JSONString(f.hunter.String()) +
		",\"sealHeight\":" + itoa(f.sealHeight) +
		",\"revealHeight\":" + itoa(f.revealHeight) +
		",\"input\":" + rule.JSONString(f.input) +
		",\"inputHex\":\"" + rule.HexView(f.input) + "\"" +
		",\"crashed\":" + strconv.FormatBool(f.crashed) + "}"
}

// GetBounty returns one bounty as JSON.
func GetBounty(id uint64) string {
	v := bounties.Get(padID(id))
	if v == nil {
		return "null"
	}
	return bountyJSON(v.(*bounty))
}

// ListBounties returns up to limit (max 50) bounties, newest first, as
// a JSON array. status filters by "open", "settling", "broken" or "" for all.
func ListBounties(offset, limit int, status string) string {
	if limit < 1 || limit > MaxListLimit {
		limit = MaxListLimit
	}
	if offset < 0 {
		offset = 0
	}
	var sb strings.Builder
	sb.WriteString("[")
	n, skipped := 0, 0
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*bounty)
		if status != "" && b.status != status {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(bountyJSON(b))
		n++
		return n >= limit
	})
	sb.WriteString("]")
	return sb.String()
}

// SealStatus tells whether a seal is stored on a bounty, and at which
// height. Seals are public hashes, so this leaks nothing.
func SealStatus(id uint64, seal string) string {
	v := bounties.Get(padID(id))
	if v == nil {
		return "null"
	}
	sv := v.(*bounty).seals.Get(seal)
	if sv == nil {
		return "{\"exists\":false}"
	}
	r := sv.(*sealRec)
	return "{\"exists\":true,\"hunter\":" + rule.JSONString(r.hunter.String()) + ",\"height\":" + itoa(r.height) + "}"
}

// Stats returns totals and the live solvency check as JSON.
func Stats() string {
	return "{\"bounties\":" + strconv.Itoa(bounties.Size()) +
		",\"broken\":" + strconv.Itoa(brokenCount) +
		",\"totalPaid\":" + itoa(totalPaid) +
		",\"totalHeld\":" + itoa(totalHeld) +
		",\"realmBalance\":" + itoa(realmBalance()) +
		",\"height\":" + itoa(height()) +
		",\"hub\":" + rule.JSONString(HubPath) + "}"
}
