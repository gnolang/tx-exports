package spike

import "strconv"

var calls int

// SpendLike mirrors leash.Spend's signature: (cur, uint64, string, int64, string) (bool, string).
func SpendLike(cur realm, mid uint64, to string, amount int64, memo string) (bool, string) {
	calls++
	ok := amount > 0
	return ok, "mid=" + strconv.FormatUint(mid, 10) + ";to=" + to + ";amount=" + strconv.FormatInt(amount, 10) + ";memo=" + memo
}

// CreateLike mirrors leash.Create's int / int64 parameter mix and its uint64 return.
func CreateLike(cur realm, agent string, perTx, windowCap, windowSecs int64, maxTx, trip int, ttl int64) uint64 {
	calls++
	return uint64(perTx + windowCap + windowSecs + int64(maxTx) + int64(trip) + ttl)
}

func Render(string) string { return strconv.Itoa(calls) }
