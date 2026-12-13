package revealcheck

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

func describe(id int) string {
	p := polls[id]
	return "### Poll " + strconv.Itoa(id) + " · " + p.title + "\n\n**" + p.phase() + "** · " + strconv.Itoa(len(p.votes)) + " sealed · " + strconv.Itoa(p.yes) + " yes · " + strconv.Itoa(p.no) + " no\n\nReveal from " + time.Unix(p.close, 0).UTC().Format(time.RFC3339) + " until " + time.Unix(p.end, 0).UTC().Format(time.RFC3339) + "\n\n"
}

// Render("proof/ID/ADDRESS") is the compact read contract for the local checker.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 3 && parts[0] == "proof" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || !validAddressText(parts[2]) || polls[id] == nil {
			return "missing"
		}
		digest, rev, opened, phase := Current(id, address(parts[2]))
		return strings.Join([]string{"rc1", runtime.ChainID(), strconv.Itoa(id), parts[2], strconv.Itoa(rev), digest, strconv.FormatBool(opened), phase, strconv.FormatInt(runtime.ChainHeight(), 10)}, "|")
	}
	if len(parts) == 2 && parts[0] == "poll" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || polls[id] == nil {
			return "Poll not found"
		}
		return describe(id)
	}
	page := "# RevealCheck\n\nWhich backup opens your latest vote? [Check files locally](https://jonas-augustinus-linus.github.io/revealcheck/).\n\n"
	page += "Use Create for an open yes/no poll. Commit a SHA-256 hash with expected revision 0 for your first vote. Replace it with the current revision before voting ends. Reveal the matching choice and salt once during the reveal window. Never post a backup file.\n\n"
	page += "Read a public commitment at :proof/POLL/ADDRESS or a poll at :poll/POLL. No funds required beyond network fees and storage.\n\n"
	for i := total; i > 0 && i > total-5; i-- {
		page += describe(i)
	}
	return page
}

func validAddressText(s string) bool {
	if len(s) != 40 || s[:2] != "g1" {
		return false
	}
	for i := 2; i < len(s); i++ {
		if !strings.Contains("023456789acdefghjklmnpqrstuvwxyz", s[i:i+1]) {
			return false
		}
	}
	return true
}
