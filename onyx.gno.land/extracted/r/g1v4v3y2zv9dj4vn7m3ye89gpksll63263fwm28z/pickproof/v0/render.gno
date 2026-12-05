package pickproof

import (
	"strconv"
	"strings"
	"time"
)

// Render shows the round list at "" and one round at "<id>" (Gnoweb).
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	if !validID(path) || rounds.Get(key(path)) == nil {
		return "# Round not found\n\n[All rounds](" + pagePath + ")\n"
	}
	return renderRound(mustGet(path))
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# PickProof\n\nFair draws for scarce slots. Provable, not promised.\n\n")
	b.WriteString("Entries freeze before the randomness exists. The randomness is a drand beacon verified on-chain. ")
	b.WriteString("Anyone can recompute the result.\n\n")
	if rounds.Size() == 0 {
		b.WriteString("No rounds yet.\n")
		return b.String()
	}
	b.WriteString("| # | Round | State | Entries | Slots | Deposit |\n|---|---|---|---|---|---|\n")
	n := 0
	rounds.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Round)
		b.WriteString("| " + r.ID + " | [" + r.Title + "](" + pagePath + ":" + r.ID + ") | " + r.State.String() +
			" | " + strconv.Itoa(len(r.Entries)) + " | " + strconv.Itoa(r.Slots) + " | " + gnot(r.Deposit) + " |\n")
		n++
		return n >= 50
	})
	return b.String()
}

func renderRound(r *Round) string {
	var b strings.Builder
	b.WriteString("# " + r.Title + "\n\n")
	if r.Description != "" {
		b.WriteString(r.Description + "\n\n")
	}
	b.WriteString("**State:** " + r.State.String() + " · " + nextStep(r) + "\n\n")

	b.WriteString("## Rules (fixed at creation)\n\n| | |\n|---|---|\n")
	b.WriteString("| Round | " + r.ID + " |\n")
	if r.Category != "" {
		b.WriteString("| Category | " + r.Category + " |\n")
	}
	b.WriteString("| Organiser | " + r.Organiser.String() + " |\n")
	b.WriteString("| Slots | " + strconv.Itoa(r.Slots) + " |\n")
	b.WriteString("| Minimum entries | " + strconv.Itoa(r.MinEntries) + " |\n")
	b.WriteString("| Deposit | " + gnot(r.Deposit) + " (refundable; forfeited only if you are offered a slot and don't claim it) |\n")
	b.WriteString("| Registration ends | " + when(r.RegEnd) + " |\n")
	b.WriteString("| Claim window | " + strconv.FormatInt(r.ClaimWindow/60, 10) + " minutes per offer |\n")
	if r.Eligibility != "" {
		b.WriteString("| Eligibility (informational) | " + r.Eligibility + " |\n")
	}
	b.WriteString("\n## Entries (" + strconv.Itoa(len(r.Entries)) + ")\n\n")

	if len(r.Order) > 0 {
		b.WriteString("| Position | Address | Slot |\n|---|---|---|\n")
		for p, a := range r.Order {
			if p >= 200 {
				b.WriteString("| … | " + strconv.Itoa(len(r.Order)-200) + " more | |\n")
				break
			}
			b.WriteString("| " + strconv.Itoa(p+1) + " | " + a.String() + " | " + slotWord(r.SlotState[p]) + " |\n")
		}
	} else {
		for i, a := range r.Entries {
			if i >= 100 {
				b.WriteString("- …and " + strconv.Itoa(len(r.Entries)-100) + " more\n")
				break
			}
			b.WriteString("- " + a.String() + "\n")
		}
	}

	b.WriteString("\n## Verify\n\n")
	if r.EntriesHash == "" {
		b.WriteString("Verification data appears when the round closes.\n")
	} else {
		b.WriteString("| | |\n|---|---|\n| Entries hash | `" + r.EntriesHash + "` |\n")
		if r.NeedsDraw {
			b.WriteString("| drand round (evmnet) | " + strconv.FormatUint(r.DrandRound, 10) + " |\n")
			b.WriteString("| drand request | " + r.RequestID + " |\n")
			if r.Randomness != "" {
				b.WriteString("| Randomness | `" + r.Randomness + "` |\n| Seed | `" + r.Seed + "` |\n")
			}
		} else if r.State != StateCancelled {
			b.WriteString("| Draw | not needed: entries ≤ slots, everyone is offered a slot |\n")
		}
		b.WriteString("\nRaw data: `RoundJSON(\"" + r.ID + "\")`. Recompute it with the PickProof verifier.\n")
	}
	b.WriteString("\n[All rounds](" + pagePath + ")\n")
	return b.String()
}

func nextStep(r *Round) string {
	now := time.Now().Unix()
	switch r.State {
	case StateRegistrationOpen:
		if now < r.RegEnd {
			return "call `Enter` to join (send " + gnot(r.Deposit) + ")"
		}
		return "registration is over: anyone can call `Close`"
	case StateAwaitingRandomness:
		if now > r.ClosedAt+RandomnessTimeout {
			return "randomness never arrived: anyone can call `CancelStuck` (full refunds)"
		}
		return "waiting for drand round " + strconv.FormatUint(r.DrandRound, 10) + ", then anyone can call `Draw`"
	case StateClaiming:
		if now > r.Deadline {
			return "claim deadline passed: anyone can call `Advance`"
		}
		return "offered entrants call `Claim` before " + when(r.Deadline)
	case StateCompleted:
		return "completed: entrants call `Withdraw`"
	case StateCancelled:
		return "cancelled (" + r.CancelReason + "): entrants call `Withdraw` for a full refund"
	}
	return ""
}

func gnot(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1000000, 10)
	frac := ugnot % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func when(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}
