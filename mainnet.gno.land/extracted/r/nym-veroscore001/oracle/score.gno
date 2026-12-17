package oracle

import "gno.land/r/sys/users"

// FormulaVersion names the weights below. They are fixed in this code on purpose: a realm
// that gates on a score must not see the formula change under it. New weights mean a new
// realm version; the facts stay readable by any formula through FactsOf.
const FormulaVersion = "1"

const (
	namePoints     = 10 // a registered username
	vouchWorth     = 5  // each voucher that still counts
	maxVouchPoints = 15
	minVoucherBase = 50 // base person score a voucher needs, to vouch and to count
)

// personScore is the base person score: how costly the wallet would be to fake from its
// proven facts and its username, 0 to 100, without vouches.
func personScore(addr address, f *Facts) int {
	return atMost(factsPoints(f)+nameScore(addr), 100)
}

// factsPoints is the part of the person score that comes from proven facts, 0 to 90.
func factsPoints(f *Facts) int {
	return sum(personFactPoints(f))
}

// personFactPoints are the points each person fact gives, in leafKeys order (gs to ak):
// roots 30 (the same key in an airdrop snapshot long ago), gno.land 35 (days and breadth,
// never raw call counts, which a script inflates) and AtomOne 25 (age, votes and stake held
// with the same key). Almost every active gnoland-1 wallet is an old airdrop wallet (87%
// of them on 2026-12-02), so age alone separates little: what the key does weighs most.
func personFactPoints(f *Facts) []int {
	return []int{
		flagPoints(f.GnoGenesis, 12),   // gs
		atMost(f.GnoDays, 10) * 2,      // gd
		atMost(f.GnoRealms, 5) * 3,     // gr
		flagPoints(f.AtoneGenesis, 10), // ag
		flagPoints(f.HubGenesis, 8),    // hg
		atMost(f.AtoneAge/30, 10),      // aa
		atMost(f.AtoneVotes, 5) * 2,    // av
		atMost(f.AtoneStaked/30, 5),    // ak
	}
}

// nameScore is 10 for a wallet with a registered username, read live from r/sys/users.
func nameScore(addr address) int {
	if users.ResolveAddress(addr) != nil {
		return namePoints
	}
	return 0
}

// contributionScore is what the wallet built and did for gno.land, 0 to 100.
func contributionScore(f *Facts) int {
	return atMost(sum(contributionFactPoints(f)), 100)
}

// contributionFactPoints are the points each contribution fact gives, in leafKeys order
// (pk to va): builder 60 (packages, other namespaces importing them, wallets using its
// realms) and governance and network 40.
func contributionFactPoints(f *Facts) []int {
	us := 0
	switch {
	case f.Users >= 100:
		us = 15
	case f.Users >= 25:
		us = 10
	case f.Users >= 5:
		us = 5
	}
	return []int{
		atMost(f.Packages, 3) * 5,   // pk
		atMost(f.Importers, 3) * 10, // im
		us,                          // us
		flagPoints(f.GovDAO, 25),    // gv
		flagPoints(f.Validator, 15), // va
	}
}

func flagPoints(v bool, n int) int {
	if v {
		return n
	}
	return 0
}

func sum(l []int) int {
	n := 0
	for _, v := range l {
		n += v
	}
	return n
}

func atMost(n, limit int) int {
	if n > limit {
		return limit
	}
	return n
}
