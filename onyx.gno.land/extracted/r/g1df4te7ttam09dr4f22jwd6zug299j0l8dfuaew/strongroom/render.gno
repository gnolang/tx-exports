package strongroom

import (
	"strconv"
	"strings"

	"gno.land/p/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom/multisig"
)

// Render serves gnoweb pages:
//
//	""                 all safes
//	"safe/<id>"        one safe and its proposals
//	"owner/<address>"  safes an address belongs to
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "safe":
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "invalid safe id"
		}
		v := safes.Get(key(id))
		ok := v != nil
		if !ok {
			return "safe not found"
		}
		return renderSafe(v.(*safe))
	case len(parts) == 2 && parts[0] == "owner":
		return renderOwner(address(parts[1]))
	}
	return "not found"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Strongroom\n\nMultisig treasuries for Gno.land. Each safe has its own address; funds move only when k of n owners approve and the timelock passes.\n\n")
	b.WriteString("| Safe | Owners | Threshold | Balance |\n|---|---|---|---|\n")
	safes.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*safe)
		b.WriteString("| [" + esc(s.name) + "](:safe/" + s.idStr() + ") | " + itoa(len(s.ms.Owners())) + " | " + itoa(s.ms.Threshold()) + " | " + gnot(Balance(s.id)) + " |\n")
		return false
	})
	return b.String()
}

func renderSafe(s *safe) string {
	var b strings.Builder
	t := now()
	b.WriteString("# " + esc(s.name) + "\n\n")
	b.WriteString("- **Address:** `" + SafeAddress(s.id).String() + "`\n")
	b.WriteString("- **Balance:** " + gnot(Balance(s.id)) + "\n")
	b.WriteString("- **Policy:** " + itoa(s.ms.Threshold()) + " of " + itoa(len(s.ms.Owners())) + " owners, timelock " + dur(s.ms.Delay()) + "\n")
	if amt, period := s.ms.Allowance(); amt > 0 {
		b.WriteString("- **Allowance:** " + gnot(amt) + " per " + dur(period) + " skips the timelock (" + gnot(s.ms.Remaining(t)) + " left)\n")
	}
	b.WriteString("\n## Owners\n\n")
	for _, o := range s.ms.Owners() {
		b.WriteString("- `" + o.String() + "`\n")
	}
	b.WriteString("\n## Proposals\n\n| # | Kind | Detail | Approvals | Status |\n|---|---|---|---|---|\n")
	s.ms.Proposals(func(p *multisig.Proposal) bool {
		b.WriteString("| " + u64(p.ID) + " | " + p.Kind.String() + " | " + esc(detail(p)) + " | " +
			itoa(s.ms.ApprovalCount(p)) + "/" + itoa(s.ms.Threshold()) + " | " + statusText(s, p, t) + " |\n")
		return false
	})
	return b.String()
}

func renderOwner(a address) string {
	var b strings.Builder
	b.WriteString("# Safes of `" + a.String() + "`\n\n")
	for _, id := range ownerSafes(a) {
		v := safes.Get(key(id))
		s := v.(*safe)
		b.WriteString("- [" + esc(s.name) + "](:safe/" + s.idStr() + ")\n")
	}
	return b.String()
}

func detail(p *multisig.Proposal) string {
	d := ""
	switch p.Kind {
	case multisig.KindTransfer:
		d = gnot(p.Amount) + " to " + p.To.String()
	case multisig.KindAddOwner, multisig.KindRemoveOwner:
		d = p.To.String()
	case multisig.KindSetThreshold:
		d = itoa(int(p.Value))
	case multisig.KindSetDelay:
		d = dur(p.Value)
	case multisig.KindSetAllowance:
		d = gnot(p.Amount) + " per " + dur(p.Value)
	case multisig.KindAction:
		d = p.Action + "(" + p.Arg + ") on " + p.Target
	}
	if p.Memo != "" {
		d += " - " + p.Memo
	}
	return d
}

func statusText(s *safe, p *multisig.Proposal, t int64) string {
	if p.Status != multisig.StatusPending {
		return p.Status.String()
	}
	ready := s.ms.ReadyAt(p)
	switch {
	case ready == 0:
		return "awaiting approvals"
	case t >= ready || s.ms.CanFastTrack(p, t):
		return "ready"
	}
	return "unlocks in " + dur(ready-t)
}

// ownerSafes lists safes a is currently an owner of.
func ownerSafes(a address) []uint64 {
	var out []uint64
	v := byOwner.Get(a.String())
	ok := v != nil
	if !ok {
		return out
	}
	for _, id := range v.([]uint64) {
		if mustSafe(id).ms.IsOwner(a) {
			out = append(out, id)
		}
	}
	return out
}

// esc keeps user text from breaking markdown tables or injecting links.
func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + " GNOT"
}

func dur(sec int64) string {
	switch {
	case sec == 0:
		return "none"
	case sec%86400 == 0:
		return strconv.FormatInt(sec/86400, 10) + "d"
	case sec%3600 == 0:
		return strconv.FormatInt(sec/3600, 10) + "h"
	case sec%60 == 0:
		return strconv.FormatInt(sec/60, 10) + "m"
	}
	return strconv.FormatInt(sec, 10) + "s"
}

func itoa(i int) string   { return strconv.Itoa(i) }
func u64(i uint64) string { return strconv.FormatUint(i, 10) }
