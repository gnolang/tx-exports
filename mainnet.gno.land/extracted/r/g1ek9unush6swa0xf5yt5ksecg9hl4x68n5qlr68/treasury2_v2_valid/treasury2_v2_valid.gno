package treasury2_v2_valid

import (
	"strconv"

	pcut "gno.land/p/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover2"
	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover2"
)

var (
	lastNote  = "Upgraded Green treasury live"
	noteCount int64
)

type Version struct{}

func (Version) VersionID() string { return "v2.0.0-valid" }
func (Version) Routes() []string  { return []string{"", "balances", "about", "stats"} }
func (Version) StateDigest() map[string]int64 {
	return map[string]int64{
		"total_supply": 10000,
		"member_count": 48,
		"fee_bps":      20,
	}
}

func (Version) Exec(cur realm, caller address, action string, arg string) string {
	switch action {
	case "note":
		noteCount++
		lastNote = arg + " (by " + caller.String()[:10] + "...)"
		return "v2.0.0-valid recorded note #" + strconv.FormatInt(noteCount, 10)
	default:
		panic("treasury2_v2_valid: unknown action: " + action)
	}
}

func (Version) Render(path string) string {
	switch path {
	case "":
		return "# Community Treasury (`v2.0.0-valid` — Green Upgraded)\n\n" +
			"- **Total Supply:** `10,000 GNOT` (conserved)\n- **Members:** `48` (+6 migrated)\n- **Protocol Fee:** `20 bps` (reduced)\n" +
			"- **Routed Notes:** `" + strconv.FormatInt(noteCount, 10) + "` — " + pcut.EscapeMarkdown(lastNote) + "\n" +
			"- **New Feature:** Live `/stats` endpoint + verified banker balance.\n"
	case "balances":
		return "## Treasury Balances (`v2.0.0-valid`)\n\n| Bucket | Amount |\n| :--- | :--- |\n| Core Vault | 7,500 GNOT |\n| Grants Pool | 2,500 GNOT |\n"
	case "about":
		return "## About Treasury (`v2.0.0-valid`)\n\nVerified Green realm promoted via Groot (`cutover2`) with matching banker balance and live write routing.\n"
	case "stats":
		return "## Live Treasury Stats (`v2.0.0-valid`)\n\nZero-downtime cutover verified. Banker balance matched on-chain. Routed notes: " + strconv.FormatInt(noteCount, 10) + ".\n"
	default:
		return "404: route not found in v2.0.0-valid"
	}
}

func Render(path string) string { return Version{}.Render(path) }

// Wire stages this realm as Green candidate "v2.0.0-valid".
// Attach -send 1000ugnot when calling Wire to match Blue's on-chain banker balance.
func Wire(cur realm) {
	rcut.StageVersion(cross(cur), "treasury", Version{})
}
