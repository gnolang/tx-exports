package kilnswitch_prod

import (
	"strings"

	ks "gno.land/p/g1p8hh3ne35s34m54kycv9k7hhe8ynk3dkyg5rlg/kilnswitch_prod"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the interactive Markdown UI in gnoweb.
func Render(path string) string {
	cleanPath := strings.TrimSpace(path)
	if cleanPath != "" {
		return renderProjectDetail(cleanPath)
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# KilnSwitch — On-Chain Feature Flag & Circuit-Breaker Registry\n\n")
	sb.WriteString("Decentralized feature toggles, gradual percentage rollouts, and emergency guardian circuit breakers for Gno.land realms.\n\n")
	sb.WriteString(ufmt.Sprintf("**Registered Projects:** %d\n\n", projects.Size()))

	if projects.Size() == 0 {
		sb.WriteString("> No projects registered yet. Call `RegisterProject(id, name, description)` to create your first flag namespace.\n")
		return sb.String()
	}

	sb.WriteString("## Registered Projects\n\n")
	sb.WriteString("| Project ID | Name | Admin | Flags | Status Page |\n")
	sb.WriteString("| :--- | :--- | :--- | :---: | :--- |\n")

	projects.Iterate("", "", func(key string, value any) bool {
		proj := value.(*Project)
		sb.WriteString(ufmt.Sprintf(
			"| `%s` | %s | `%s` | %d | [Inspect](/r/g1p8hh3ne35s34m54kycv9k7hhe8ynk3dkyg5rlg/kilnswitch_prod:%s) |\n",
			proj.ID,
			proj.Name,
			proj.Admin.String(),
			proj.Flags.Count(),
			proj.ID,
		))
		return false
	})

	sb.WriteString("\n---\n")
	sb.WriteString("### Quick Cross-Realm Integration\n")
	sb.WriteString("```go\n")
	sb.WriteString("import \"gno.land/r/g1p8hh3ne35s34m54kycv9k7hhe8ynk3dkyg5rlg/kilnswitch_prod\"\n\n")
	sb.WriteString("func Withdraw(cur realm, amount int64) {\n")
	sb.WriteString("    kilnswitch.RequireActive(\"my_vault\", \"withdrawals\")\n")
	sb.WriteString("    // ... protected logic ...\n")
	sb.WriteString("}\n")
	sb.WriteString("```\n")

	return sb.String()
}

func renderProjectDetail(projectID string) string {
	proj, ok := getProject(projectID)
	if !ok {
		return ufmt.Sprintf("# Project Not Found\n\nNo project registered with ID `%s`.\n\n[← Back to Registry](/r/g1p8hh3ne35s34m54kycv9k7hhe8ynk3dkyg5rlg/kilnswitch_prod)", projectID)
	}

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# %s (`%s`)\n\n", proj.Name, proj.ID))
	sb.WriteString(ufmt.Sprintf("%s\n\n", proj.Description))
	sb.WriteString(ufmt.Sprintf("- **Admin:** `%s`\n", proj.Admin.String()))
	sb.WriteString(ufmt.Sprintf("- **Guardians:** %d assigned\n", proj.Guardians.Size()))
	sb.WriteString(ufmt.Sprintf("- **Created at Block:** #%d\n\n", proj.CreatedAt))

	sb.WriteString("## Feature Flags & Circuit Breakers\n\n")
	if proj.Flags.Count() == 0 {
		sb.WriteString("_No flags configured yet._\n\n")
	} else {
		sb.WriteString("| Flag Key | State | Rollout | Updated Block | Audit Reason |\n")
		sb.WriteString("| :--- | :--- | :---: | :---: | :--- |\n")

		proj.Flags.Iterate(func(key string, cfg ks.FlagConfig) bool {
			status := "🟢 ACTIVE"
			if !cfg.Enabled || cfg.RolloutPct == 0 {
				status = "🔴 TRIPPED"
			}
			sb.WriteString(ufmt.Sprintf(
				"| `%s` | %s | %d%% | #%d | %s |\n",
				key,
				status,
				cfg.RolloutPct,
				cfg.UpdatedAt,
				cfg.Reason,
			))
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## On-Chain Toggle Audit Log\n\n")
	if len(proj.History) == 0 {
		sb.WriteString("_No toggle events recorded yet._\n\n")
	} else {
		sb.WriteString("| Block | Action | Flag | Result | Actor | Reason |\n")
		sb.WriteString("| :---: | :---: | :--- | :---: | :--- | :--- |\n")

		for i := len(proj.History) - 1; i >= 0; i-- {
			ev := proj.History[i]
			badge := "🟢 ACTIVE"
			if !ev.Enabled || ev.RolloutPct == 0 {
				badge = "🔴 TRIPPED"
			}
			sb.WriteString(ufmt.Sprintf(
				"| #%d | `%s` | `%s` | %s (%d%%) | `%s` | %s |\n",
				ev.BlockHeight,
				ev.Action,
				ev.FlagKey,
				badge,
				ev.RolloutPct,
				shortAddr(ev.Actor),
				ev.Reason,
			))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("[← Back to All Projects](/r/g1p8hh3ne35s34m54kycv9k7hhe8ynk3dkyg5rlg/kilnswitch_prod)\n")
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
