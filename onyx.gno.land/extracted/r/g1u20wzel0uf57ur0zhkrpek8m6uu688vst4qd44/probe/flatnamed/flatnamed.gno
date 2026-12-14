package flatnamed

type Receipt struct {
	OrderID string
	Amount  int64
}

type Ledger map[string]Receipt

var orders = make(Ledger)

func (l Ledger) put(orderID string) {
	l[orderID] = Receipt{OrderID: orderID, Amount: 1}
}

func Put(cur realm, orderID string) {
	orders.put(orderID)
}

func Has(orderID string) bool {
	_, ok := orders[orderID]
	return ok
}
