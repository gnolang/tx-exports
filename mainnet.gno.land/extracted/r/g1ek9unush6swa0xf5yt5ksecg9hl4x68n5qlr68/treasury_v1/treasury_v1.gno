package treasury_v1

import (
	pcut "gno.land/p/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
)

type Version struct{}

func (Version) VersionID() string { return "v1.0.0" }
func (Version) Routes() []string  { return []string{"", "balances", "about"} }
func (Version) StateDigest() map[string]int64 {
	return map[string]int64{
		"total_supply": 10000,
		"member_count": 42,
		"fee_bps":      25,
	}
}
func (Version) Render(path string) string {
	switch path {
	case "":
		return "# Community Treasury (`v1.0.0` — Blue)\n\n" +
			"- **Total Supply:** `10,000 GNOT`\n- **Members:** `42`\n- **Protocol Fee:** `25 bps`\n"
	case "balances":
		return "## Treasury Balances (`v1.0.0`)\n\n| Bucket | Amount |\n| :--- | :--- |\n| Core Vault | 7,500 GNOT |\n| Grants Pool | 2,500 GNOT |\n"
	case "about":
		return "## About Treasury (`v1.0.0`)\n\nIndependent Blue realm registered on Cutover.\n"
	default:
		return "404: route not found in v1.0.0"
	}
}

func Render(path string) string { return Version{}.Render(path) }

// Wire registers this independent realm as the initial Blue version of "treasury" on r/cutover.
func Wire(cur realm) {
	rules := []pcut.Rule{
		{Key: "total_supply", Kind: pcut.RuleExactMatch},
		{Key: "member_count", Kind: pcut.RuleNoDecrease},
		{Key: "fee_bps", Kind: pcut.RuleMaxValue, Threshold: 100},
		{Key: "balances", Kind: pcut.RuleRequiredRoute},
		{Key: "about", Kind: pcut.RuleRequiredRoute},
	}
	rcut.RegisterApp(cross(cur), "treasury", Version{}, rules, true)
}
