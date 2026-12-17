// Package power works out how concentrated voting power is.
//
// Voting model (the only one supported, on purpose):
//   - Each holder has a whole-number weight (votes).
//   - A holder may hand all of its votes to one other holder (delegation).
//     Delegation follows chains: A -> B -> C means C votes with A's and B's weight.
//   - A proposal passes when YES weight * Den > TotalWeight * Num.
//     Example: Num=1, Den=2 means "more than half of all votes".
//   - No quorum, no abstentions, no vetoes.
//
// It never guesses. If a delegation points to an unknown holder or forms a
// loop, the result is Grey ("not enough information") with the reason.
package power

// Holder is one voter and its own (not delegated) weight.
type Holder struct {
	ID     string
	Weight int64
}

// Threshold is the pass rule: YES * Den > Total * Num.
type Threshold struct {
	Num int64
	Den int64
}

// Verdict levels.
const (
	Red   = "red"   // one controller can pass proposals alone
	Amber = "amber" // a small group (<= SmallGroup) can pass proposals
	Green = "green" // no group of SmallGroup or fewer can pass proposals
	Grey  = "grey"  // the information is incomplete; nothing is claimed
)

// Controller is a holder that ends up voting, with everything delegated to it.
type Controller struct {
	ID     string
	Weight int64    // own weight + all weight delegated to it
	From   []string // holders whose votes reach this controller (including itself)
	Parts  []Holder // the same holders with the weight each one brings
}

// Result is the full answer.
type Result struct {
	Verdict     string
	Reason      string // filled for Grey
	Total       int64
	PassNumber  int // smallest group that can pass a proposal (0 if Grey or impossible)
	BlockNumber int // smallest group that can stop any proposal (0 if Grey or impossible)
	PassGroup   []Controller
	BlockGroup  []Controller
	Controllers []Controller // sorted by weight, largest first
	TopShareBP  int64        // largest controller's share in basis points (10000 = 100%)
	MaxHops     int          // longest delegation chain followed (0 = no delegation)
}

// MaxChain caps how long one delegation chain may be before the result is Grey.
// It stops a deliberately deep chain from using too much gas.
const MaxChain = 32

// Analyze resolves delegations and computes the Pass and Block Numbers.
// delegations maps holder ID -> holder ID it hands its votes to.
// smallGroup is the largest group size still counted as "small" (Amber).
func Analyze(holders []Holder, delegations map[string]string, th Threshold, smallGroup int) Result {
	res := Result{}
	if th.Den <= 0 || th.Num < 0 || th.Num >= th.Den {
		res.Verdict = Grey
		res.Reason = "invalid threshold"
		return res
	}
	if len(holders) == 0 {
		res.Verdict = Grey
		res.Reason = "no holders declared"
		return res
	}

	weights := map[string]int64{}
	order := []string{}
	for _, h := range holders {
		if h.ID == "" {
			res.Verdict = Grey
			res.Reason = "holder with empty ID"
			return res
		}
		if h.Weight < 0 {
			res.Verdict = Grey
			res.Reason = "negative weight for " + h.ID
			return res
		}
		if _, dup := weights[h.ID]; dup {
			res.Verdict = Grey
			res.Reason = "duplicate holder " + h.ID
			return res
		}
		weights[h.ID] = h.Weight
		order = append(order, h.ID)
		res.Total += h.Weight
	}
	if res.Total == 0 {
		res.Verdict = Grey
		res.Reason = "total voting weight is zero"
		return res
	}

	// Follow each holder's delegation chain to its final controller.
	final := map[string]string{}
	for _, id := range order {
		seen := map[string]bool{id: true}
		node := id
		hops := 0
		for {
			next, ok := delegations[node]
			if !ok || next == node {
				break
			}
			if _, known := weights[next]; !known {
				res.Verdict = Grey
				res.Reason = node + " delegates to unknown holder " + next
				return res
			}
			if seen[next] {
				res.Verdict = Grey
				res.Reason = "delegation loop involving " + next
				return res
			}
			seen[next] = true
			node = next
			hops++
			if hops > MaxChain {
				res.Verdict = Grey
				res.Reason = "delegation chain longer than the limit starting at " + id
				return res
			}
		}
		if hops > res.MaxHops {
			res.MaxHops = hops
		}
		final[id] = node
	}

	// Add up weight per controller, keeping first-seen order for stable output.
	byID := map[string]*Controller{}
	ctrlOrder := []string{}
	for _, id := range order {
		c := final[id]
		ctl, ok := byID[c]
		if !ok {
			ctl = &Controller{ID: c}
			byID[c] = ctl
			ctrlOrder = append(ctrlOrder, c)
		}
		ctl.Weight += weights[id]
		ctl.From = append(ctl.From, id)
		ctl.Parts = append(ctl.Parts, Holder{ID: id, Weight: weights[id]})
	}
	for _, c := range ctrlOrder {
		res.Controllers = append(res.Controllers, *byID[c])
	}
	sortDesc(res.Controllers)
	res.TopShareBP = res.Controllers[0].Weight * 10000 / res.Total

	// Pass Number: taking the largest controllers first is always optimal.
	var sum int64
	for i, c := range res.Controllers {
		sum += c.Weight
		if sum*th.Den > res.Total*th.Num {
			res.PassNumber = i + 1
			res.PassGroup = res.Controllers[:i+1]
			break
		}
	}
	// Block Number: smallest group whose removal leaves the rest unable to pass.
	sum = 0
	for i, c := range res.Controllers {
		sum += c.Weight
		rest := res.Total - sum
		if !(rest*th.Den > res.Total*th.Num) {
			res.BlockNumber = i + 1
			res.BlockGroup = res.Controllers[:i+1]
			break
		}
	}

	switch {
	case res.PassNumber == 0:
		// Cannot happen with Num < Den and Total > 0, kept for safety.
		res.Verdict = Grey
		res.Reason = "no group can pass a proposal"
	case res.PassNumber == 1:
		res.Verdict = Red
	case res.PassNumber <= smallGroup:
		res.Verdict = Amber
	default:
		res.Verdict = Green
	}
	return res
}

// sortDesc sorts by weight, largest first; ties keep their order (stable).
func sortDesc(cs []Controller) {
	for i := 1; i < len(cs); i++ {
		j := i
		for j > 0 && cs[j].Weight > cs[j-1].Weight {
			cs[j], cs[j-1] = cs[j-1], cs[j]
			j--
		}
	}
}
