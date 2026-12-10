package power

import (
	"strconv"
	"strings"
)

// VerdictLine explains a verdict in plain words. It describes voting power
// under the stated rule only; it does not claim anyone owns the organisation.
func VerdictLine(r Result) string {
	switch r.Verdict {
	case Red:
		return "One member can pass proposals alone under these rules."
	case Amber:
		return "A small group can pass proposals under these rules."
	case Green:
		return "No small group can pass proposals under these rules."
	default:
		return "Not enough information to say: " + r.Reason
	}
}

// Badge is a short label for the verdict.
func Badge(r Result) string {
	switch r.Verdict {
	case Red:
		return "RED"
	case Amber:
		return "AMBER"
	case Green:
		return "GREEN"
	default:
		return "GREY"
	}
}

// RuleText describes a threshold in words, e.g. "more than 1/2 of all votes".
func RuleText(th Threshold) string {
	return "more than " + strconv.FormatInt(th.Num, 10) + "/" + strconv.FormatInt(th.Den, 10) + " of all votes"
}

// Percent formats basis points as a percentage with two decimals.
func Percent(bp int64) string {
	whole := bp / 100
	frac := bp % 100
	f := strconv.FormatInt(frac, 10)
	if frac < 10 {
		f = "0" + f
	}
	return strconv.FormatInt(whole, 10) + "." + f + "%"
}

// Share returns weight/total as basis points.
func Share(weight, total int64) int64 {
	if total <= 0 {
		return 0
	}
	return weight * 10000 / total
}

// PathText shows how one controller got its votes, e.g.
// "bob: 50 votes (bob 30 + ann 20)".
func PathText(c Controller) string {
	var sb strings.Builder
	sb.WriteString(c.ID + ": " + strconv.FormatInt(c.Weight, 10) + " votes")
	if len(c.Parts) > 1 {
		sb.WriteString(" (")
		for i, p := range c.Parts {
			if i > 0 {
				sb.WriteString(" + ")
			}
			sb.WriteString(p.ID + " " + strconv.FormatInt(p.Weight, 10))
		}
		sb.WriteString(")")
	}
	return sb.String()
}

func groupNames(cs []Controller) string {
	names := []string{}
	for _, c := range cs {
		names = append(names, c.ID)
	}
	return strings.Join(names, ", ")
}

// Markdown renders a full report for one rule.
func Markdown(r Result, th Threshold) string {
	var sb strings.Builder
	sb.WriteString("**" + Badge(r) + "**: " + VerdictLine(r) + "\n\n")
	sb.WriteString("Rule: a proposal passes with " + RuleText(th) + ". No quorum, abstentions or vetoes are modelled.\n\n")
	if r.Verdict == Grey {
		return sb.String()
	}
	sb.WriteString("- Pass Number: **" + strconv.Itoa(r.PassNumber) + "** (" + groupNames(r.PassGroup) + ")\n")
	sb.WriteString("- Block Number: **" + strconv.Itoa(r.BlockNumber) + "** (" + groupNames(r.BlockGroup) + ")\n")
	sb.WriteString("- Largest share: " + Percent(r.TopShareBP) + "\n")
	sb.WriteString("- Longest hand-over chain: " + strconv.Itoa(r.MaxHops) + " hop(s)\n")
	sb.WriteString("- Total votes: " + strconv.FormatInt(r.Total, 10) + "\n\n")
	sb.WriteString("Who holds the votes, largest first:\n\n")
	for _, c := range r.Controllers {
		sb.WriteString("- " + PathText(c) + ", " + Percent(Share(c.Weight, r.Total)) + "\n")
	}
	return sb.String()
}

// JSON renders the key numbers as a small JSON object. IDs are expected to be
// plain names or addresses (letters, digits, '_' and '-'), so no escaping is needed.
func JSON(r Result, th Threshold) string {
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString("\"verdict\":\"" + r.Verdict + "\"")
	if r.Verdict == Grey {
		sb.WriteString(",\"reason\":\"" + strings.ReplaceAll(r.Reason, "\"", "'") + "\"")
	}
	sb.WriteString(",\"rule\":{\"num\":" + strconv.FormatInt(th.Num, 10) + ",\"den\":" + strconv.FormatInt(th.Den, 10) + "}")
	sb.WriteString(",\"pass\":" + strconv.Itoa(r.PassNumber))
	sb.WriteString(",\"block\":" + strconv.Itoa(r.BlockNumber))
	sb.WriteString(",\"topShareBP\":" + strconv.FormatInt(r.TopShareBP, 10))
	sb.WriteString(",\"maxHops\":" + strconv.Itoa(r.MaxHops))
	sb.WriteString(",\"total\":" + strconv.FormatInt(r.Total, 10))
	sb.WriteString(",\"passGroup\":[")
	for i, c := range r.PassGroup {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("\"" + c.ID + "\"")
	}
	sb.WriteString("]}")
	return sb.String()
}
