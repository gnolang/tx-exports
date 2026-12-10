package keys

import (
	"strconv"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the public Trust page: the pause state, scheduled governance,
// every key and pending proposal, the attester set, and recent events. Kids
// are restricted to [A-Za-z0-9._-] on input; free text goes through sanitize.
func Render(path string) string {
	now := time.Now().Unix()
	out := "# Totient key registry (v2)\n\n" +
		"Google's RS256 keys, as posted by attesters. A key is usable only after " +
		strconv.Itoa(threshold) + " of the " + strconv.Itoa(len(attesters)) +
		" current attesters post the same modulus and a 24-hour public delay passes with no veto. " +
		"Revocation is permanent, and changes to the attesters or admin wait 48 hours in public.\n\n"
	if paused {
		out += "> **Paused** by `" + pausedBy.String() + "`: " + sanitize.InlineText(pauseReason) +
			". No logins succeed until " + strconv.Itoa(threshold) + " attesters unpause (" +
			strconv.Itoa(countCurrent(unpauseVotes)) + " so far).\n\n"
	}
	out += "## Keys\n\n| kid | Status | Approvals | Active from | Expires |\n| --- | --- | --- | --- | --- |\n"
	if keys.Size() == 0 {
		out += "| none yet | | | | |\n"
	}
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*Key)
		out += "| `" + k.Kid + "` | " + status(k, now) + " | " + strconv.Itoa(countCurrent(k.Approvals)) + "/" +
			strconv.Itoa(threshold) + " | " + fmtTime(k.ActiveFrom) + " | " + fmtTime(k.Expires) + " |\n"
		return false
	})
	if proposals.Size() > 0 {
		out += "\n## Awaiting approvals\n\n| kid | Modulus fingerprint | Approvals |\n| --- | --- | --- |\n"
		proposals.Iterate("", "", func(_ string, v any) bool {
			p := v.(*proposal)
			out += "| `" + p.Kid + "` | `" + fingerprint(p.Modulus) + "` | " +
				strconv.Itoa(countCurrent(p.Approvals)) + "/" + strconv.Itoa(threshold) + " |\n"
			return false
		})
	}
	out += "\n## Attesters\n\n"
	for _, a := range attesters {
		out += "- `" + a.String() + "`\n"
	}
	out += "\nAdmin: `" + admin.String() + "`\n"
	if pendingSet != nil {
		out += "\n**Scheduled:** attesters `" + joinAddrs(pendingSet.Attesters) + "`, threshold " +
			strconv.Itoa(pendingSet.Threshold) + ", from " + fmtTime(pendingSet.ETA) + ".\n"
	}
	if pendingAdmin != nil {
		out += "\n**Scheduled:** admin hand-over to `" + pendingAdmin.Admin.String() + "`, from " +
			fmtTime(pendingAdmin.ETA) + ".\n"
	}
	out += "\n## Recent events\n\n"
	if logs.Size() == 0 {
		out += "No events yet.\n"
	}
	logs.ReverseIterate("", "", func(_ string, v any) bool {
		out += "- " + sanitize.InlineText(v.(string)) + "\n"
		return false
	})
	return out
}

func status(k *Key, now int64) string {
	switch {
	case k.Revoked:
		return "revoked"
	case k.Vetoed:
		return "vetoed: " + sanitize.TableCell(k.VetoReason)
	case now < k.ActiveFrom:
		return "in public delay"
	case now >= k.Expires:
		return "expired"
	case paused:
		return "paused"
	}
	return "active"
}
