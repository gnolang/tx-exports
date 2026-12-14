package settle

import "sort"

// Groups returns the zero-sum groups Minimal settles independently. Each
// group pays only within itself and needs len(group)-1 transfers, so when
// the search is exact Minimal makes (non-zero participants) - len(groups)
// transfers. When Minimal falls back to Greedy, Groups returns a single group
// and Minimal makes at most n-1 transfers. Zero balances are left out,
// each group is sorted by ID, and groups are ordered by their first ID.
// Input rules are the same as Minimal's.
func Groups(balances []Balance) ([][]Balance, error) {
	nz, err := prepare(balances)
	if err != nil {
		return nil, err
	}
	return groups(nz, ExactLimit), nil
}

// groups partitions validated non-zero balances exactly when there are at
// most limit of them (clamped to MaxExactLimit), else returns one group.
func groups(nz []Balance, limit int) [][]Balance {
	if len(nz) == 0 {
		return [][]Balance{}
	}
	if limit > MaxExactLimit {
		limit = MaxExactLimit
	}
	if len(nz) > limit || !posSumFits(nz) {
		return [][]Balance{nz}
	}
	gs := exactGroups(nz)
	sort.Sort(byFirstID(gs))
	return gs
}

type byFirstID [][]Balance

func (s byFirstID) Len() int           { return len(s) }
func (s byFirstID) Less(i, j int) bool { return s[i][0].ID < s[j][0].ID }
func (s byFirstID) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }
