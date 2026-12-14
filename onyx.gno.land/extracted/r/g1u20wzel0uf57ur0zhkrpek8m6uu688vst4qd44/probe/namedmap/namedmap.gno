package namedmap

type Receipt struct {
	OrderID string
	Amount  int64
}

type Ledger map[address]map[string]Receipt

var orders = make(Ledger)

func (l Ledger) put(buyer address, orderID string) {
	buyerOrders := l[buyer]
	if buyerOrders == nil {
		buyerOrders = make(map[string]Receipt)
		l[buyer] = buyerOrders
	}
	buyerOrders[orderID] = Receipt{OrderID: orderID, Amount: 1}
}

func Put(cur realm, orderID string) {
	orders.put(cur.Previous().Address(), orderID)
}

func Has(buyer address) bool {
	return len(orders[buyer]) > 0
}
