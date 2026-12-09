package keys

import (
	"strconv"
	"time"
)

// Render is the public Trust page: every key, its approvals and status, the
// attester set, and the recent event log.
func Render(path string) string {
	now := time.Now().Unix()
	out := "# Totient key registry\n\n" +
		"Google's RS256 keys, as posted by attesters. A key is usable only after " +
		strconv.Itoa(threshold) + " of " + strconv.Itoa(len(attesters)) +
		" attesters post the same modulus and a 24-hour public delay passes with no veto.\n\n" +
		"## Keys\n\n| kid | Status | Approvals | Active from | Expires |\n| --- | --- | --- | --- | --- |\n"
	if keys.Size() == 0 {
		out += "| none yet | | | | |\n"
	}
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*Key)
		out += "| `" + k.Kid + "` | " + status(k, now) + " | " + strconv.Itoa(len(k.Approvals)) + "/" + strconv.Itoa(threshold) + " | "
		if k.ActiveFrom != 0 {
			out += fmtTime(k.ActiveFrom) + " | " + fmtTime(k.Expires)
		} else {
			out += "– | –"
		}
		out += " |\n"
		return false
	})
	out += "\n## Attesters\n\n"
	for _, a := range attesters {
		out += "- `" + a.String() + "`\n"
	}
	out += "\nAdmin of the attester set: `" + admin.String() + "` (to move to GovDAO).\n\n## Recent events\n\n"
	if len(events) == 0 {
		out += "No events yet.\n"
	}
	for i := len(events) - 1; i >= 0; i-- {
		out += "- " + events[i] + "\n"
	}
	return out
}

func status(k *Key, now int64) string {
	switch {
	case k.Revoked:
		return "revoked"
	case k.VetoedBy != "":
		return "vetoed"
	case k.ActiveFrom == 0:
		return "awaiting approvals"
	case now < k.ActiveFrom:
		return "in public delay"
	case now >= k.Expires:
		return "expired"
	}
	return "active"
}
