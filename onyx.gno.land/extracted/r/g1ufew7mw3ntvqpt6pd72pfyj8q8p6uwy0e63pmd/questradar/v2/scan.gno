package questradar

import (
	"strconv"
	"strings"
	"time"
)

// A stable cursor is the first excluded id. Insertions can change the head,
// never the rows behind a cursor. Later snapshots may still see new states.
func sweep(parts []string) string {
	if len(parts) != 3 {
		return badRoute()
	}
	actor := address(parts[2])
	if !actor.IsValid() {
		return "{\"schema\":\"claimcheck/scan/1\",\"code\":\"BAD_ADDRESS\"}"
	}
	cur := nextID
	if parts[1] != "head" {
		n, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || n < 1 || n > nextID || dec(n) != parts[1] {
			return badRoute()
		}
		cur = n
	}
	start, now := cur, time.Now().Unix()
	count := int64(0)
	var out strings.Builder
	for cur > 0 && start-cur < pageSize {
		cur--
		q := mustGetQuest(cur)
		r := assess(*q, actor, now)
		if r.Next == "ClaimQuest" {
			count++
		}
		if parts[0] == "scan" {
			if start-cur > 1 {
				out.WriteString(",")
			}
			out.WriteString(machine(r, false))
		} else {
			out.WriteString("- **" + r.Code + "** · " + href("#"+dec(cur), "check/"+dec(cur)+"/"+string(actor)) +
				" · " + amount(r.Locked) + " locked · " + plain(q.Title) + "\n")
		}
	}
	cursor, nav := "", ""
	if cur > 0 {
		cursor = dec(cur)
		nav = href("Inspect older quests", "mine/"+cursor+"/"+string(actor))
	}
	if parts[0] == "mine" {
		return "# Your ClaimCheck\n\n**" + dec(count) + " of " + dec(start-cur) + "** on this page can be claimed by " + string(actor) + ".\n\n" +
			"At " + stamp(now) + ". This is not a reservation.\n\n" + out.String() + "\n" + nav + " · " +
			href("JSON", "scan/"+parts[1]+"/"+string(actor)) + " · " + href("Board", "")
	}
	return "{\"schema\":\"claimcheck/scan/1\",\"can_claim_count\":" + dec(count) + ",\"before\":\"" + cursor + "\",\"rows\":[" + out.String() + "]}"
}
