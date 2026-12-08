package audit

import "strconv"

// Render is the Clarion Certified board.
func Render(path string) string {
	out := "# Clarion Certified\n\n"
	out += "An on-chain fairness auditor. Anyone can call `Audit(target, roundID)`: the VM reads that realm's own proof, recomputes the outcome with the realm's own published code, and records the verdict here. " +
		"A realm is **Clarion Certified** while every round audited so far has passed.\n\n"
	out += "FairDrop and Tavern21 are other teams' projects; their schemes and code are theirs. Clarion only checks that their results follow from their own rules, and holds its own realms to the same test.\n\n"
	out += "| realm | built by | rounds passed | rounds failed | audits run | last audit | status |\n|---|---|---|---|---|---|---|\n"
	targets.Iterate("", "", func(_ string, v interface{}) bool {
		t := v.(*target)
		status := "not audited yet"
		switch {
		case t.Failed > 0:
			status = "✗ failed an audit"
		case t.Passed > 0:
			status = "✓ Clarion Certified"
		}
		last := "never"
		if t.LastAt > 0 {
			last = "block " + strconv.FormatInt(t.LastAt, 10)
		}
		out += "| `" + t.Name + "` | " + t.Author + " | " + strconv.Itoa(t.Passed) + " | " + strconv.Itoa(t.Failed) + " | " +
			strconv.Itoa(t.Audits) + " | " + last + " | " + status + " |\n"
		return false
	})
	out += "\n## Latest audits\n\n"
	if nextSeq == 0 {
		return out + "_None yet. Run one: `Audit(\"fairdrop\", 1)`._\n"
	}
	out += "| # | realm | round | verdict | why | block | by |\n|---|---|---|---|---|---|---|\n"
	shown := 0
	log.ReverseIterate("", "", func(_ string, v interface{}) bool {
		e := v.(*entry)
		verdict := "✓ pass"
		if !e.Pass {
			verdict = "✗ fail"
		}
		out += "| " + strconv.FormatUint(e.Seq, 10) + " | `" + e.Target + "` | " + e.Subject + " | " + verdict + " | " + e.Reason +
			" | " + strconv.FormatInt(e.Height, 10) + " | `" + short(e.By) + "` |\n"
		shown++
		return shown >= 25
	})
	return out
}

func short(a string) string {
	if len(a) <= 16 {
		return a
	}
	return a[:10] + "…" + a[len(a)-4:]
}
