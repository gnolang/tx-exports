package embedded

type Quote struct {
	Buyer  address
	Amount int64
}

type Receipt struct {
	OrderID string
	Quote
}

var receipts = make(map[string]Receipt)

func Put(cur realm, orderID string) {
	receipts[orderID] = Receipt{OrderID: orderID, Quote: Quote{Buyer: cur.Previous().Address(), Amount: 1}}
}

func Amount(orderID string) int64 {
	return receipts[orderID].Amount
}
