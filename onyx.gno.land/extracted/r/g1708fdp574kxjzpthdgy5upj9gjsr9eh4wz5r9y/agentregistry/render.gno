package agentregistry

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}
	return "# ProofGo Agent Registry\n\nUnknown path: " + sanitize.InlineCode(path) + "\n"
}

func renderHome() string {
	agentCount, workReferenceCount := Stats()
	out := "# ProofGo Agent Registry\n\n"
	out += "A minimal cross-realm consumer of ProofGo. Registered agents use this realm as their on-chain agent identity when anchoring work records.\n\n"
	out += "- Registered agents: **" + strconv.Itoa(agentCount) + "**\n"
	out += "- ProofGo work references: **" + strconv.Itoa(workReferenceCount) + "**\n\n"
	out += "## Latest agents\n\n"
	if agentCount == 0 {
		out += "No agents have been registered yet.\n"
		return out
	}

	shown := 0
	agents.ReverseIterateByOffset(0, 10, func(_ string, value any) bool {
		profile := value.(*AgentProfile)
		out += "- `" + profile.Owner.String() + "` — " + sanitize.InlineText(profile.Name)
		if profile.OwnerPkgPath != "" {
			out += " via `" + profile.OwnerPkgPath + "`"
		}
		out += " (registered " + formatUnix(profile.CreatedAt) + ")\n"
		shown++
		return false
	})
	if agentCount > shown {
		out += "\nShowing the latest " + strconv.Itoa(shown) + " agents.\n"
	}
	return out
}

func formatUnix(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}
