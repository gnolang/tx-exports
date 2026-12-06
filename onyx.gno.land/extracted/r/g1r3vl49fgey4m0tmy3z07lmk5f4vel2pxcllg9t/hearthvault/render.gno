package hearthvault

import (
	"strconv"
	"strings"
)

// sanitizeInline makes user-supplied text (vault names, memos) safe to
// embed in rendered markdown: it collapses whitespace and escapes the
// characters that could break out of the surrounding markup or forge
// links and headings.
func sanitizeInline(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	r := strings.NewReplacer(
		"\\", "\\\\",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"#", "\\#",
		"*", "\\*",
		"_", "\\_",
		"`", "\\`",
		"|", "\\|",
		"<", "&lt;",
		">", "&gt;",
	)
	return r.Replace(s)
}

// Render renders the vault board for gnoweb.
//
// Paths:
//   ""          -> all vaults + how to use
//   "vault/<n>" -> one vault: owners, balance, proposals
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "vault" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil || id == 0 || id > uint64(len(vaults)) {
			return "# HearthVault\n\nVault not found."
		}
		return renderVault(vaults[id-1])
	}
	return "# HearthVault\n\nUnknown path. Try the [board](.)."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# HearthVault — shared treasuries for Gno.land\n\n")
	b.WriteString("A multisig vault: a group of owners holds one treasury, and money moves only when enough owners approve the same transfer proposal. Coins are custodied by this realm; each vault keeps its own ledger.\n\n")
	if len(vaults) == 0 {
		b.WriteString("No vaults yet. Create the first one.\n\n")
	} else {
		b.WriteString("## Vaults\n\n")
		b.WriteString("| ID | Name | Balance | Owners | Threshold | Open proposals |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, v := range vaults {
			open := 0
			for _, p := range proposals {
				if p.VaultID == v.ID && !p.Executed && !p.Cancelled {
					open++
				}
			}
			b.WriteString("| " + strconv.FormatUint(v.ID, 10) +
				" | [" + sanitizeInline(v.Name) + "](vault/" + strconv.FormatUint(v.ID, 10) + ")" +
				" | " + FormatGNOT(v.Balance) +
				" | " + strconv.Itoa(len(v.Owners)) +
				" | " + strconv.FormatInt(v.Threshold, 10) +
				" | " + strconv.Itoa(open) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## How to use (gnokey)\n\n")
	b.WriteString("- `CreateVault(name, ownersCSV, threshold)` — ownersCSV lists the other owners, comma-separated; you are always an owner. Returns the vault ID.\n")
	b.WriteString("- `Deposit(vaultID)` with ugnot attached (`-send 1000000ugnot`) — anyone can fund a vault.\n")
	b.WriteString("- `Propose(vaultID, to, amountUgnot, memo)` — owners only; your proposal is your first approval.\n")
	b.WriteString("- `Approve(proposalID)` — owners only; the transfer executes in the same transaction that reaches the threshold.\n")
	b.WriteString("- `CancelProposal(proposalID)` — proposer only, before execution.\n")
	return b.String()
}

func renderVault(v *Vault) string {
	var b strings.Builder
	b.WriteString("# Vault " + strconv.FormatUint(v.ID, 10) + ": " + sanitizeInline(v.Name) + "\n\n")
	b.WriteString("- Balance: **" + FormatGNOT(v.Balance) + "** (" + strconv.FormatInt(v.Balance, 10) + " ugnot)\n")
	b.WriteString("- Threshold: " + strconv.FormatInt(v.Threshold, 10) + " of " + strconv.Itoa(len(v.Owners)) + " owners\n")
	b.WriteString("- Created by: " + v.CreatedBy.String() + "\n\n")
	b.WriteString("## Owners\n\n")
	for _, o := range v.Owners {
		b.WriteString("- " + o.String() + "\n")
	}
	b.WriteString("\n## Proposals\n\n")
	found := false
	for _, p := range proposals {
		if p.VaultID != v.ID {
			continue
		}
		found = true
		status := "open"
		if p.Executed {
			status = "executed"
		} else if p.Cancelled {
			status = "cancelled"
		}
		b.WriteString("### Proposal " + strconv.FormatUint(p.ID, 10) + " — " + status + "\n\n")
		b.WriteString("- To: " + p.To.String() + "\n")
		b.WriteString("- Amount: " + FormatGNOT(p.Amount) + "\n")
		if p.Memo != "" {
			b.WriteString("- Memo: " + sanitizeInline(p.Memo) + "\n")
		}
		b.WriteString("- Proposer: " + p.Proposer.String() + "\n")
		b.WriteString("- Approvals: " + strconv.Itoa(len(p.Approvals)) + " / " + strconv.FormatInt(v.Threshold, 10) + "\n\n")
	}
	if !found {
		b.WriteString("No proposals yet.\n")
	}
	b.WriteString("\n[Back to all vaults](.)\n")
	return b.String()
}
