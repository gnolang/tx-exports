// Package payments allocates an integer balance across weighted recipients.
package payments

const MaxRecipients = 32
const MaxWeight int64 = 10000

// Split conserves the total in the smallest denomination. Leftover units go
// to the first recipients in the input order, at most one per recipient.
func Split(total int64, weights []int64) ([]int64, bool) {
	if total < 0 || len(weights) < 1 || len(weights) > MaxRecipients {
		return nil, false
	}
	var combined int64
	for _, weight := range weights {
		if weight < 1 || weight > MaxWeight {
			return nil, false
		}
		combined += weight
	}
	whole, fraction := total/combined, total%combined
	shares := make([]int64, len(weights))
	unassigned := total
	for i, weight := range weights {
		shares[i] = whole*weight + fraction*weight/combined
		unassigned -= shares[i]
	}
	for i := int64(0); i < unassigned; i++ {
		shares[int(i)]++
	}
	return shares, true
}
