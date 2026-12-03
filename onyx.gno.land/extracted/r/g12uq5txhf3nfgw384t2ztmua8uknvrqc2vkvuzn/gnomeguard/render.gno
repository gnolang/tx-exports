// Render is the gnoweb page for Gnome Guard. It is Markdown, rendered by
// gnoweb on the realm's page. It only prints values the realm itself
// stores (owner, balances, limits, allowlist, history) — there are no
// free-text inputs anywhere in this realm, so nothing user-typed can
// reach this output unescaped.
package gnomeguard

// Render shows the vault dashboard: status, limits, daily spend, the
// allowlist, recent withdrawals, and the gnokey commands to use it.
func Render(path string) string {
	s := "# Gnome Guard\n\n"
	s += "A self-custody guard vault on Gno.land. You set the rules; the realm enforces them on every withdrawal.\n\n"

	if !ownerSet {
		s += "> **Not claimed yet.** The deployer must call `ClaimOwner` first — until then nobody can deposit or withdraw.\n\n"
	} else {
		s += "Owner: `" + owner.String() + "`\n\n"
	}

	if paused {
		s += "> **PAUSED.** Withdrawals are rejected until the owner calls `SetPaused(false)`.\n\n"
	} else {
		s += "Status: **live**\n\n"
	}

	s += "## Vault\n\n"
	s += "| | |\n| --- | --- |\n"
	s += "| Balance | " + formatGNOT(vaultBalance) + " GNOT (" + itoa64(vaultBalance) + " ugnot) |\n"
	s += "| Total deposited | " + formatGNOT(totalDeposited) + " GNOT |\n"
	s += "| Total withdrawn | " + formatGNOT(totalWithdrawn) + " GNOT |\n"
	s += "| Withdrawals | " + itoa64(withdrawCount) + " |\n\n"

	s += "## Rules (set by the owner)\n\n"
	s += "| Rule | Value |\n| --- | --- |\n"
	s += "| Max per transaction | " + formatGNOT(maxPerTx) + " GNOT |\n"
	s += "| Daily limit | " + formatGNOT(dailyLimit) + " GNOT |\n"
	s += "| Spent today | " + formatGNOT(spentToday) + " GNOT |\n"
	s += "| Cooldown between withdrawals | " + itoa64(cooldownBlocks) + " blocks (~" + itoa64(cooldownBlocks*7/2) + "s) |\n"
	if allowlistEnabled {
		s += "| Destination allowlist | **on** |\n\n"
	} else {
		s += "| Destination allowlist | off (any address) |\n\n"
	}

	if len(allowlistList) > 0 {
		s += "### Allowlisted destinations\n\n"
		for _, a := range allowlistList {
			s += "- `" + a.String() + "`\n"
		}
		s += "\n"
	}

	s += "## Recent withdrawals\n\n"
	if len(history) == 0 {
		s += "None yet.\n\n"
	} else {
		s += "| To | Amount | Height |\n| --- | --- | --- |\n"
		for _, e := range history {
			s += "| `" + e.To.String() + "` | " + formatGNOT(e.Amount) + " GNOT | " + itoa64(e.Height) + " |\n"
		}
		s += "\n"
	}

	s += "## How to use it\n\n"
	s += "Deploy path: `" + pkgPath + "`\n\n"
	s += "```\n"
	s += "# Claim ownership (once, right after deploy)\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func ClaimOwner -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n"
	s += "# Deposit 5 GNOT\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func Deposit -send 5000000ugnot -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n"
	s += "# Withdraw 0.5 GNOT to an address\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func Withdraw -args <g1-address> -args 500000 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n"
	s += "```\n\n"
	s += "Honest limit: this realm guards only the GNOT inside the vault. GNOT left in a normal wallet can always be sent with a plain bank transfer — no realm can intercept that. Move funds into the vault to protect them.\n"
	return s
}
