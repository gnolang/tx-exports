// Package contributions stores references and aggregates accepted open-source work.
package contributions

import "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/validation/v1"

type Record struct {
	Project     string
	Work        string
	Contributor address
	Evidence    string
	AcceptedAt  int64
}

func New(project, work string, contributor address, evidence string, acceptedAt int64) (Record, bool) {
	if !validation.ID(project) || !validation.ID(work) || !contributor.IsValid() ||
		!validation.Digest(evidence) || acceptedAt <= 0 {
		return Record{}, false
	}
	return Record{project, work, contributor, evidence, acceptedAt}, true
}

type Totals struct {
	Accepted uint64
	Paid     int64
}

// Add records an accepted contribution with a confirmed payout, which can be
// zero for unpaid work. The consumer must deduplicate by work identifier.
func (t Totals) Add(payout int64) (Totals, bool) {
	const maxAmount int64 = 1<<63 - 1
	if payout < 0 || t.Paid < 0 || payout > maxAmount-t.Paid || t.Accepted == ^uint64(0) {
		return t, false
	}
	t.Accepted++
	t.Paid += payout
	return t, true
}
