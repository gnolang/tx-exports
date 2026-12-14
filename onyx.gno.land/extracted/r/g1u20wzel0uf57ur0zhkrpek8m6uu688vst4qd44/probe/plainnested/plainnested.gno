package plainnested

type Receipt struct {
	OrderID string
	Amount  int64
}

var orders = make(map[address]map[string]Receipt)

func Put(cur realm, orderID string) {
	buyer := cur.Previous().Address()
	buyerOrders := orders[buyer]
	if buyerOrders == nil {
		buyerOrders = make(map[string]Receipt)
		orders[buyer] = buyerOrders
	}
	buyerOrders[orderID] = Receipt{OrderID: orderID, Amount: 1}
}

func Has(buyer address) bool {
	return len(orders[buyer]) > 0
}
