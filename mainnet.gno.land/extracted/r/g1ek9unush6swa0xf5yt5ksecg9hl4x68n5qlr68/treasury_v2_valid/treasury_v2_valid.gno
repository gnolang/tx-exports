package treasury_v2_valid

import (
	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
)

// Version preserves total_supply, grows members, lowers fee_bps, preserves all v1 routes,
// and adds /stats so Cutover's Accelerator promotes it atomically in 1 transaction.
type Version struct{}

func (Version) VersionID() string { return "v2.0.0-valid" }
func (Version) Routes() []string  { return []string{"", "balances", "about", "stats"} }
func (Version) StateDigest() map[string]int64 {
	return map[string]int64{
		"total_supply": 10000,
		"member_count": 45,
		"fee_bps":      20,
	}
}
func (Version) Render(path string) string {
	switch path {
	case "":
		return "# Community Treasury (`v2.0.0-valid` — Green Promoted)\n\n" +
			"- **Total Supply:** `10,000 GNOT` *(conserved)*\n- **Members:** `45` *(+3)*\n- **Protocol Fee:** `20 bps`\n- **New Route:** `/stats`\n"
	case "balances":
		return "## Treasury Balances (`v2.0.0-valid`)\n\n| Bucket | Amount |\n| :--- | :--- |\n| Core Vault | 7,500 GNOT |\n| Grants Pool | 2,500 GNOT |\n"
	case "about":
		return "## About Treasury (`v2.0.0-valid`)\n\nUpgraded atomically via Cutover with zero downtime.\n"
	case "stats":
		return "## Treasury Stats (`v2.0.0-valid`)\n\n- Zero-downtime cutover verified.\n- All v1 invariants preserved.\n"
	default:
		return "404: route not found in v2.0.0-valid"
	}
}

func Render(path string) string { return Version{}.Render(path) }

// Wire stages this valid Green realm on r/cutover across realm boundaries.
func Wire(cur realm) {
	rcut.StageVersion(cross(cur), "treasury", Version{})
}
