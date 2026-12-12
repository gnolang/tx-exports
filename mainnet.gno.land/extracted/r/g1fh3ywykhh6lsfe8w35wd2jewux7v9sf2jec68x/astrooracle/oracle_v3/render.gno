package oracle_v3

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/committee"
)

func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "feed/") {
		return renderFeedDetail(strings.TrimPrefix(path, "feed/"))
	}
	return renderOverview()
}

func renderOverview() string {
	var b strings.Builder
	b.WriteString("# AstroOracle v3 â€” Single-Verification Merkle Batch + Stateless Pull Oracle\n\n")
	status := "ACTIVE"
	if globalPaused {
		status = "PAUSED"
	}
	b.WriteString("- **Status:** ")
	b.WriteString(status)
	b.WriteString("\n- **Chain ID:** `")
	b.WriteString(runtime.ChainID())
	b.WriteString("`\n- **Committee Epoch:** ")
	b.WriteString(strconv.FormatUint(committee.CurrentEpoch(), 10))
	b.WriteString(" (Quorum ")
	b.WriteString(strconv.Itoa(committee.GetThreshold()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(committee.ActiveCount()))
	b.WriteString(")\n- **Fee Escrow Enabled:** ")
	b.WriteString(strconv.FormatBool(feeEscrowEnabled))
	b.WriteString("\n\n")

	feedIDs := ListFeeds()
	if len(feedIDs) == 0 {
		b.WriteString("_No v3 feeds registered yet._\n")
		return b.String()
	}

	now := time.Now().Unix()
	b.WriteString("## Registered v3 Feeds\n\n")
	b.WriteString("| ID | Feed | Latest Price | Round | Age (s) | State |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for _, name := range feedIDs {
		fs := feedsByName[name]
		state := "ACTIVE"
		if fs.config.Paused {
			state = "PAUSED"
		}
		latest, ok := fs.history.Latest()
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(int(fs.numericID)))
		b.WriteString(" | `")
		b.WriteString(name)
		b.WriteString("` | ")
		if !ok {
			b.WriteString("- | 0 | - | ")
			b.WriteString(state)
			b.WriteString(" |\n")
			continue
		}
		age := now - latest.Timestamp
		if age > fs.config.HeartbeatSec && state == "ACTIVE" {
			state = "STALE"
		}
		b.WriteString("$")
		b.WriteString(types_v2.FormatFixed(latest.Price, latest.Decimals))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(latest.RoundID, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(age, 10))
		b.WriteString(" | ")
		b.WriteString(state)
		b.WriteString(" |\n")
	}
	b.WriteString("\nRoutes: `:feed/<FEED_NAME>`\n")
	return b.String()
}

func renderFeedDetail(feedName string) string {
	fs, ok := feedsByName[feedName]
	if !ok {
		return "# Feed not found\n"
	}
	var b strings.Builder
	b.WriteString("# Feed #")
	b.WriteString(strconv.Itoa(int(fs.numericID)))
	b.WriteString(" â€” `")
	b.WriteString(feedName)
	b.WriteString("`\n\n- **Decimals:** ")
	b.WriteString(strconv.Itoa(int(fs.config.Decimals)))
	b.WriteString("\n- **Heartbeat:** ")
	b.WriteString(strconv.FormatInt(fs.config.HeartbeatSec, 10))
	b.WriteString("s\n- **History:** ")
	b.WriteString(strconv.Itoa(fs.history.Count()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(fs.history.Capacity()))
	b.WriteString(" rounds\n")
	return b.String()
}
