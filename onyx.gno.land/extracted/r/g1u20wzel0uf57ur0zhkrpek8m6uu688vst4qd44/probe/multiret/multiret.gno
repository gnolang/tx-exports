package multiret

import "strconv"

type Quote struct {
	Buyer   address
	Version int64
	Amount  int64
}

var last Quote

func (q Quote) Fields() (string, string, string) {
	return q.Buyer.String(), strconv.FormatInt(q.Version, 10), strconv.FormatInt(q.Amount, 10)
}

func Set(cur realm, amount int64) {
	last = Quote{Buyer: cur.Previous().Address(), Version: 1, Amount: amount}
}

func Last() (string, string, string) {
	return last.Fields()
}
