package idox_pools_router

import (
	"strconv"
	"strings"

	"gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/idox_pools"
)

func CreateContractPoolCSV(
	cur realm,
	title string,
	locationID string,
	docRef string,
	loanClass string,
	contractor address,
	baseBudget int64,
	contingencyBps int64,
	seniorTarget int64,
	juniorTarget int64,
	seniorYieldBps int64,
	juniorYieldBps int64,
	minSeedTotal int64,
	seedWindowBlocks int64,
	maxSinglePayout int64,
	cooldownBlocks int64,
	milestoneTitlesCSV string,
	requiredBadgesCSV string,
	allocationsCSV string,
) uint64 {
	titles := splitTrim(milestoneTitlesCSV)
	badges := splitTrim(requiredBadgesCSV)
	rawAllocs := splitTrim(allocationsCSV)
	if len(titles) == 0 || len(titles) != len(badges) || len(titles) != len(rawAllocs) {
		panic("milestone CSV length mismatch")
	}
	allocs := make([]int64, len(rawAllocs))
	for i, s := range rawAllocs {
		v, err := strconv.ParseInt(s, 10, 64)
		if err != nil || v <= 0 {
			panic("invalid milestone allocation: " + s)
		}
		allocs[i] = v
	}
	return idox_pools.CreateContractPool(
		cross(cur),
		title,
		locationID,
		docRef,
		loanClass,
		contractor,
		baseBudget,
		contingencyBps,
		seniorTarget,
		juniorTarget,
		seniorYieldBps,
		juniorYieldBps,
		minSeedTotal,
		seedWindowBlocks,
		maxSinglePayout,
		cooldownBlocks,
		titles,
		badges,
		allocs,
	)
}

func splitTrim(csv string) []string {
	parts := strings.Split(csv, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}

func Render(path string) string {
	return "# Idox Pools CSV Router\n\nRoutes `MsgCall` / Adena Wallet CSV arguments to `idox_pools.CreateContractPool`.\n"
}
