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
	out += "A multi-agent cross-realm consumer of ProofGo v3. Registered agents use stable agent-specific sub-realm identities when anchoring work records.\n\n"
	out += "- Registered agents: **" + strconv.Itoa(agentCount) + "**\n"
	out += "- ProofGo work references: **" + strconv.Itoa(workReferenceCount) + "**\n\n"
	out += "## Latest agents\n\n"
	if agentCount == 0 {
		out += "No agents have been registered yet.\n"
		return out
	}

	profiles := LatestAgents(10)
	for _, profile := range profiles {
		out += "- `" + sanitize.InlineText(profile.AgentID) + "` — " + sanitize.InlineText(profile.Name)
		out += " by `" + profile.Owner.String() + "`"
		if profile.OwnerPkgPath != "" {
			out += " via `" + profile.OwnerPkgPath + "`"
		}
		out += " (registered " + formatUnix(profile.CreatedAt) + ")\n"
	}
	if agentCount > len(profiles) {
		out += "\nShowing the latest " + strconv.Itoa(len(profiles)) + " agents in registration order.\n"
	}
	return out
}

func formatUnix(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}
