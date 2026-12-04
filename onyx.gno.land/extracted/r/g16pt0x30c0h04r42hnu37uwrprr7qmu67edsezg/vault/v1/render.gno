package vault

import (
	"strconv"
	"strings"
	"time"
)

// Render shows how the vault works at the realm's root, and a vault's
// state at the owner's address, such as /r/gnowt/vault/v1:g1....
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	found := vaults.Get(path)
	if found == nil {
		return "# Vault not found\n\nThis address has no vault.\n"
	}
	return renderVault(path, found.(*vault), time.Now())
}

func renderHome() string {
	return "# Vault\n\n" +
		"Holds ugnot for many owners. Each owner withdraws up to a daily " +
		"limit, counted over a rolling 24 hours, on their own signature. " +
		"Larger withdrawals, and changes to the limit or guardian, need the " +
		"owner's guardian to approve.\n\n" +
		"Open vaults: " + strconv.Itoa(vaults.Size()) + "\n\n" +
		"View a vault at `:<owner address>`.\n"
}

func renderVault(owner string, ownerVault *vault, now time.Time) string {
	var markdown strings.Builder
	markdown.WriteString("# Vault of " + owner + "\n\n")
	markdown.WriteString("| Field | Value |\n| --- | --- |\n")
	markdown.WriteString("| Guardian | " + ownerVault.guardian.String() + " |\n")
	markdown.WriteString("| Balance | " + formatUgnot(ownerVault.balanceInUgnot) + " |\n")
	markdown.WriteString("| Daily limit | " + formatUgnot(ownerVault.dailyLimitInUgnot) + " |\n")
	markdown.WriteString("| Left in the last 24 hours | " +
		formatUgnot(ownerVault.remainingDailyLimitInUgnot(now)) + " |\n")

	markdown.WriteString("\n## Withdrawals waiting for the guardian\n\n")
	if len(ownerVault.pendingWithdrawals) == 0 {
		markdown.WriteString("None.\n")
	} else {
		markdown.WriteString("| Id | Recipient | Amount | Requested |\n| --- | --- | --- | --- |\n")
		for _, withdrawal := range ownerVault.pendingWithdrawals {
			markdown.WriteString("| " + strconv.FormatUint(withdrawal.id, 10) +
				" | " + withdrawal.recipient.String() +
				" | " + formatUgnot(withdrawal.amountInUgnot) +
				" | " + withdrawal.requestedAt.UTC().Format(time.RFC3339) + " |\n")
		}
	}

	markdown.WriteString("\n## Rule change waiting for the guardian\n\n")
	proposed := ownerVault.pendingRuleChange
	if proposed == nil {
		markdown.WriteString("None.\n")
	} else {
		markdown.WriteString("New guardian " + proposed.guardian.String() +
			", new daily limit " + formatUgnot(proposed.dailyLimitInUgnot) +
			", proposed " + proposed.proposedAt.UTC().Format(time.RFC3339) + ".\n")
	}
	return markdown.String()
}

func formatUgnot(amountInUgnot int64) string {
	return strconv.FormatInt(amountInUgnot, 10) + " ugnot"
}
