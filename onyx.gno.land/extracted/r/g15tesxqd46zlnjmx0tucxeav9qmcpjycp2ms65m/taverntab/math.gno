package taverntab

// This file is the whole financial brain of Tavern Tab. It is pure:
// no chain state, no caller, no coins — just integer arithmetic that
// can be tested exhaustively and audited line by line.
//
// Two promises are kept here, exactly, in ugnot:
//
//  1. Apportionment never creates or loses a single ugnot. Splitting
//     100 ugnot three ways gives 34/33/33, not 33/33/33 with one
//     ugnot quietly evaporating (the bug in most bill splitters).
//  2. A tab with n members can always be settled in at most n-1
//     payments, however many expenses went into it.

// apportion splits amount across weights using the largest-remainder
// method (the same method used to allocate parliamentary seats):
// everyone first gets the floor of their exact share, then the
// leftover ugnot — always fewer than the number of people — go one
// each to the largest fractional remainders. Ties break towards the
// earlier member, so the result is deterministic on every node.
//
// Preconditions (enforced by callers): amount > 0, every weight in
// [1, MaxWeight], amount <= MaxAmountUgnot. Those bounds keep
// amount*weight below 10^18, safely inside int64.
func apportion(amount int64, weights []int64) []int64 {
	n := len(weights)
	out := make([]int64, n)
	if n == 0 {
		return out
	}
	var total int64
	for _, w := range weights {
		total += w
	}
	remainders := make([]int64, n)
	var assigned int64
	for i, w := range weights {
		exact := amount * w // share numerator over `total`
		out[i] = exact / total
		remainders[i] = exact - out[i]*total
		assigned += out[i]
	}
	// Hand out the leftover ugnot, largest remainder first.
	leftover := amount - assigned // 0 <= leftover < n
	order := rankDesc(remainders)
	for k := int64(0); k < leftover; k++ {
		out[order[k]]++
	}
	return out
}

// transfer is one payment in a settlement plan: member `from` pays
// member `to` exactly `amount` ugnot.
type transfer struct {
	from   int
	to     int
	amount int64
}

// planTransfers turns net balances (positive = is owed money,
// negative = owes money, always summing to zero) into a short list
// of payments that zeroes everybody.
//
// Honesty note: the *globally* smallest number of payments is
// NP-hard in general (it contains subset-sum), so no honest bill
// splitter can promise it on-chain. What this function does promise,
// and what the tests verify:
//
//   - every payment is positive and between a real debtor and a
//     real creditor;
//   - applying the plan zeroes every balance to the ugnot;
//   - the plan never has more than (non-zero members - 1) payments;
//   - exact debtor/creditor matches are settled directly first, so
//     the common cases people actually notice ("I owe exactly what
//     she is owed, why am I paying two people?") come out optimal;
//   - the output is deterministic: largest balances first, ties by
//     member order.
func planTransfers(nets []int64) []transfer {
	work := make([]int64, len(nets))
	copy(work, nets)
	var plan []transfer

	// Pass 1: exact matches. A debtor who owes precisely what a
	// creditor is owed pays that creditor, and both leave the board.
	for i, v := range work {
		if v >= 0 {
			continue
		}
		for j, w := range work {
			if w == -v && w > 0 {
				plan = append(plan, transfer{from: i, to: j, amount: w})
				work[i] = 0
				work[j] = 0
				break
			}
		}
	}

	// Pass 2: greedy sweep. Largest debtor pays largest creditor;
	// each payment retires at least one of them, which is exactly
	// where the n-1 bound comes from.
	for {
		debtor, creditor := -1, -1
		for i, v := range work {
			if v < 0 && (debtor < 0 || v < work[debtor]) {
				debtor = i
			}
			if v > 0 && (creditor < 0 || v > work[creditor]) {
				creditor = i
			}
		}
		if debtor < 0 || creditor < 0 {
			break
		}
		amount := work[creditor]
		if -work[debtor] < amount {
			amount = -work[debtor]
		}
		plan = append(plan, transfer{from: debtor, to: creditor, amount: amount})
		work[debtor] += amount
		work[creditor] -= amount
	}
	return plan
}

// rankDesc returns indices sorted by value descending, ties by
// ascending index. Insertion sort: n is at most MaxMembers (32),
// so clarity beats asymptotics, and there is no sort-package
// comparator to get subtly non-deterministic.
func rankDesc(values []int64) []int {
	order := make([]int, len(values))
	for i := range order {
		order[i] = i
	}
	for i := 1; i < len(order); i++ {
		for j := i; j > 0; j-- {
			a, b := order[j-1], order[j]
			if values[a] > values[b] || (values[a] == values[b] && a < b) {
				break
			}
			order[j-1], order[j] = b, a
		}
	}
	return order
}

func abs64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}
