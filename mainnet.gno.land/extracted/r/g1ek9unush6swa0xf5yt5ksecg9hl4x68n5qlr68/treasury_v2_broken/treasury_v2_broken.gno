package treasury_v2_broken

import (
	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
)

// Version intentionally leaks 500 GNOT, regresses members, breaches the 100 bps fee cap,
// and drops /balances so Cutover's Brake deterministically blocks promotion.
type Version struct{}

func (Version) VersionID() string { return "v2.0.0-broken" }
func (Version) Routes() []string  { return []string{"", "about"} }
func (Version) StateDigest() map[string]int64 {
	return map[string]int64{
		"total_supply": 9500,
		"member_count": 40,
		"fee_bps":      250,
	}
}
func (Version) Render(path string) string {
	switch path {
	case "":
		return "# Community Treasury (`v2.0.0-broken`)\n\nBuggy candidate with supply leak.\n"
	case "about":
		return "## About (`v2.0.0-broken`)\n"
	default:
		return ""
	}
}

func Render(path string) string { return Version{}.Render(path) }

// Wire stages this broken Green realm on r/cutover across realm boundaries.
func Wire(cur realm) {
	rcut.StageVersion(cross(cur), "treasury", Version{})
}
