package oracle_v2

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

// Render renders a human-readable GnoWeb dashboard for oracle_v2, individual feeds, and signer quorum.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "signers" {
		return renderSigners()
	}
	if strings.HasPrefix(path, "feed/") {
		feedID := strings.TrimPrefix(path, "feed/")
		return renderFeedDetail(feedID)
	}
	return renderOverview()
}

func renderOverview() string {
	var b strings.Builder
	b.WriteString("# AstroOracle v2 â€” M-of-N Pull + Push + Stateless Price Feeds\n\n")

	status := "ACTIVE"
	if globalPaused {
		status = "PAUSED"
	}
	b.WriteString("- **Status:** ")
	b.WriteString(status)
	b.WriteString("\n- **Chain ID:** `")
	b.WriteString(runtime.ChainID())
	b.WriteString("`\n- **Quorum:** ")
	b.WriteString(strconv.Itoa(signers.Threshold()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(signers.Count()))
	b.WriteString(" Ed25519 signers\n- **Admin:** `")
	b.WriteString(admin.String())
	b.WriteString("`\n- **Guardian:** `")
	b.WriteString(guardian.String())
	b.WriteString("`\n\n")

	feedIDs := ListFeeds()
	if len(feedIDs) == 0 {
		b.WriteString("_No feeds registered yet._\n")
		return b.String()
	}

	now := time.Now().Unix()
	b.WriteString("## Registered Feeds\n\n")
	b.WriteString("| Feed | Latest Price | Round | Age (s) | Effective Max Dev | State |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")

	for _, id := range feedIDs {
		fs := feeds[id]
		state := "ACTIVE"
		if fs.config.Paused {
			state = "PAUSED"
		}
		effMaxDev := effectiveMaxDevLocked(fs, now)
		latest, ok := fs.history.Latest()
		if !ok {
			b.WriteString("| `")
			b.WriteString(id)
			b.WriteString("` | - | 0 | - | ")
			b.WriteString(strconv.FormatUint(effMaxDev, 10))
			b.WriteString(" bps | ")
			b.WriteString(state)
			b.WriteString(" |\n")
			continue
		}

		age := now - latest.Timestamp
		if age > fs.config.HeartbeatSec && state == "ACTIVE" {
			state = "STALE"
		}
		b.WriteString("| `")
		b.WriteString(id)
		b.WriteString("` | $")
		b.WriteString(types_v2.FormatFixed(latest.Price, latest.Decimals))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(latest.RoundID, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(age, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(effMaxDev, 10))
		b.WriteString(" bps | ")
		b.WriteString(state)
		b.WriteString(" |\n")
	}

	b.WriteString("\nRoutes: `:signers` Â· `:feed/<FEED_ID>`\n")
	return b.String()
}

func renderFeedDetail(feedID string) string {
	fs, ok := feeds[feedID]
	if !ok {
		return "# Feed Not Found\n\nUnknown feed `" + feedID + "`.\n"
	}

	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# Feed: `")
	b.WriteString(feedID)
	b.WriteString("`\n\n")
	b.WriteString("- **Decimals:** ")
	b.WriteString(strconv.Itoa(int(fs.config.Decimals)))
	b.WriteString("\n- **Heartbeat:** ")
	b.WriteString(strconv.FormatInt(fs.config.HeartbeatSec, 10))
	b.WriteString("s\n- **Base Max Deviation:** ")
	b.WriteString(strconv.FormatUint(fs.config.MaxDeviationBps, 10))
	b.WriteString(" bps (Effective: ")
	b.WriteString(strconv.FormatUint(effectiveMaxDevLocked(fs, now), 10))
	b.WriteString(" bps)\n- **Ring Buffer:** ")
	b.WriteString(strconv.Itoa(fs.history.Count()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(fs.history.Capacity()))
	b.WriteString(" rounds\n")

	if twap, err := fs.history.ComputeTWAP(fs.config.HeartbeatSec, now); err == nil {
		b.WriteString("- **On-chain TWAP (heartbeat window):** $")
		b.WriteString(types_v2.FormatFixed(twap, fs.config.Decimals))
		b.WriteString("\n")
	}

	recent := fs.history.Recent(10)
	if len(recent) == 0 {
		b.WriteString("\n_No rounds recorded yet._\n")
		return b.String()
	}

	b.WriteString("\n## Recent Rounds\n\n")
	b.WriteString("| Round | Price | Timestamp | Block | Signers |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- |\n")
	for _, r := range recent {
		b.WriteString("| ")
		b.WriteString(strconv.FormatUint(r.RoundID, 10))
		b.WriteString(" | $")
		b.WriteString(types_v2.FormatFixed(r.Price, r.Decimals))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(r.Timestamp, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(r.BlockHeight, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.Itoa(r.SignerCount))
		b.WriteString(" |\n")
	}
	return b.String()
}

func renderSigners() string {
	var b strings.Builder
	b.WriteString("# AstroOracle v2 Signers\n\n")
	b.WriteString("- **Quorum Threshold:** ")
	b.WriteString(strconv.Itoa(signers.Threshold()))
	b.WriteString(" / ")
	b.WriteString(strconv.Itoa(signers.Count()))
	b.WriteString("\n\n| Label | Ed25519 Public Key (Hex) | Active |\n")
	b.WriteString("| :--- | :--- | :--- |\n")
	for _, s := range signers.List() {
		b.WriteString("| ")
		b.WriteString(s.Label)
		b.WriteString(" | `")
		b.WriteString(s.PubKeyHex)
		b.WriteString("` | ")
		b.WriteString(strconv.FormatBool(s.Active))
		b.WriteString(" |\n")
	}
	return b.String()
}
