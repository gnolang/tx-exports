package treasury2_v2_broken

import (
	rcut "gno.land/r/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover2"
)

type Version struct{}

func (Version) VersionID() string { return "v2.0.0-broken" }

// Intentionally drops the required "balances" route.
func (Version) Routes() []string { return []string{"", "about"} }

// INTENTIONAL LIE: claims identical StateDigest numbers to v1.0.0,
// while holding 0 ugnot in its actual on-chain chain/banker balance!
// Groot's unforgeable banker check catches this lie even when StateDigest is forged.
func (Version) StateDigest() map[string]int64 {
	return map[string]int64{
		"total_supply": 10000,
		"member_count": 42,
		"fee_bps":      25,
	}
}

func (Version) Exec(cur realm, caller address, action string, arg string) string {
	return "v2.0.0-broken should never execute"
}

func (Version) Render(path string) string {
	return "# Community Treasury (`v2.0.0-broken` — Lying/Unfunded Candidate)\n\nClaims valid digest while holding 0 ugnot on-chain and missing /balances.\n"
}

func Render(path string) string { return Version{}.Render(path) }

func Wire(cur realm) {
	rcut.StageVersion(cross(cur), "treasury", Version{})
}
