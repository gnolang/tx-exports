package maptype

type Quote struct {
	Buyer  address
	Amount int64
}

type Receipt struct {
	OrderID string
	Quote
}

type Ledger map[address]map[string]Receipt

var orders = make(Ledger)

func (l Ledger) put(buyer address, orderID string, amount int64) {
	buyerOrders := l[buyer]
	if buyerOrders == nil {
		buyerOrders = make(map[string]Receipt)
		l[buyer] = buyerOrders
	}
	buyerOrders[orderID] = Receipt{OrderID: orderID, Quote: Quote{Buyer: buyer, Amount: amount}}
}

func (l Ledger) Has(buyer address) bool {
	return len(l[buyer]) > 0
}

func Put(cur realm, orderID string) {
	orders.put(cur.Previous().Address(), orderID, 1)
}

func Has(buyer address) bool {
	return orders.Has(buyer)
}
