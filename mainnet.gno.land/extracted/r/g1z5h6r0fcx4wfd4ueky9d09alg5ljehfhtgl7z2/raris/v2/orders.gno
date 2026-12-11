package raris

import "chain"

const maxOrderLife int64 = 604_800

type order struct {
	owner     address
	signer    address
	strategy  string
	side      string
	status    string
	units     int64
	limit     int64
	expires   int64
	runID     int64
	approved  bool
	executor  address
	fillPrice int64
	settled   int64
}

var nextOrderID int64
var orders = make(map[int64]*order)

func volume(units, price int64) int64 {
	if units <= 0 || units > maxUnits || price <= 0 || price > maxPrice || !validMoney(units*price) {
		panic("invalid units, price or order value")
	}
	return units * price
}

func orderLimit(s *strategy, units, limit int64) int64 {
	if s.swapToken == "" {
		return volume(units, limit)
	}
	if !validMoney(units) || !validMoney(limit) {
		panic("invalid swap units or total order limit")
	}
	return limit
}

func buyDecision(v *vault, owner address, runID, at int64) *decision {
	d := runs[runID]
	if d == nil || d.owner != owner || d.choice == "" ||
		at < d.when || at-d.when > recommendationLife {
		panic("a current treasury recommendation is required")
	}
	if !v.allowed[d.choice] || d.risk > v.limits.maxRisk || d.confidence < v.limits.minConfidence {
		panic("recommendation no longer meets the treasury policy")
	}
	if !evidenceCurrent(v, d, at) {
		panic("recommendation evidence has changed or expired")
	}
	return d
}

func PlaceBuy(cur realm, owner address, runID, units, limit, validFor int64) int64 {
	signer := noCoins(cur)
	v := getVault(owner)
	authorize(v, owner, signer)
	at := now()
	d := buyDecision(v, owner, runID, at)
	cost := orderLimit(getStrategy(d.choice), units, limit)
	if cost > v.limits.allocation-v.allocated[d.choice] {
		panic("allocation limit exceeded")
	}
	if validFor <= 0 || validFor > recommendationLife || validFor > recommendationLife-(at-d.when) {
		panic("buy order must expire within the recommendation window")
	}
	return saveOrder(v, &order{owner: owner, signer: signer, strategy: d.choice, side: "buy",
		status: "open", units: units, limit: limit, expires: at + validFor, runID: runID, approved: signer == owner})
}

func PlaceSell(cur realm, id string, units, limit, validFor int64) int64 {
	owner := noCoins(cur)
	v := getVault(owner)
	active(v)
	orderLimit(getStrategy(id), units, limit)
	if validFor <= 0 || validFor > maxOrderLife || units > v.positions[id] {
		panic("invalid sell expiry or insufficient units")
	}
	return saveOrder(v, &order{owner: owner, signer: owner, strategy: id, side: "sell",
		status: "open", units: units, limit: limit, expires: now() + validFor, approved: true})
}

func saveOrder(v *vault, o *order) int64 {
	nextOrderID++
	orders[nextOrderID] = o
	v.orderIDs = append(v.orderIDs, nextOrderID)
	chain.Emit("OrderPlaced", "order", number(nextOrderID), "owner", string(o.owner),
		"side", o.side, "strategy", o.strategy, "limit", number(o.limit))
	return nextOrderID
}

func openOrder(id int64) *order {
	o := orders[id]
	if o == nil || o.status != "open" {
		panic("order is not open")
	}
	return o
}

func ApproveOrder(cur realm, id int64) {
	owner := noCoins(cur)
	o := openOrder(id)
	if o.owner != owner || o.side != "buy" || now() >= o.expires {
		panic("a current buy order owned by this wallet is required")
	}
	o.approved = true
	chain.Emit("OrderApproved", "order", number(id), "owner", string(owner))
}

func CancelOrder(cur realm, id int64) {
	owner := noCoins(cur)
	o := openOrder(id)
	if o.owner != owner {
		panic("order owner required")
	}
	o.status = "cancelled"
	chain.Emit("OrderCancelled", "order", number(id), "owner", string(owner))
}

// FillOrder is permissionless. It settles the entire order at the current
// on-chain quote if the limit and current treasury policy permit execution.
func FillOrder(cur realm, id int64) {
	executor := noCoins(cur)
	o := openOrder(id)
	v := getVault(o.owner)
	active(v)
	at := now()
	if at >= o.expires {
		panic("order has expired")
	}
	s := getStrategy(o.strategy)
	if s.swapToken != "" {
		fillSwap(0, cur, v, o, s, at)
		chain.Emit("SwapOrderFilled", "order", number(id), "owner", string(o.owner),
			"side", o.side, "asset", s.swapToken, "units", number(o.units), "wugnot", number(o.settled))
	} else {
		if !currentQuote(s, at) {
			panic("a fresh strategy quote is required")
		}
		if o.side == "buy" {
			fillBuy(v, o, s, at)
		} else {
			fillSell(v, o, s)
		}
		chain.Emit("OrderFilled", "order", number(id), "owner", string(o.owner),
			"side", o.side, "price", number(o.fillPrice), "ugnot", number(o.settled))
	}
	o.status = "filled"
	o.executor = executor
}

func confirmBuy(v *vault, o *order, at int64) {
	buyDecision(v, o.owner, o.runID, at)
	if !o.approved && o.signer != v.agent {
		panic("agent no longer authorized")
	}
}

func fillBuy(v *vault, o *order, s *strategy, at int64) {
	confirmBuy(v, o, at)
	price := s.quote.ask
	if price > o.limit {
		panic("ask exceeds buy limit")
	}
	cost := volume(o.units, price)
	if cost > v.limits.allocation-v.allocated[o.strategy] || !o.approved && cost > v.limits.approval {
		panic("allocation limit or owner approval required")
	}
	if cost > moneyMax-s.reserve || o.units > maxUnits-s.supply {
		panic("market reserve or issued units limit exceeded")
	}
	debit(v, cost, at)
	s.reserve += cost
	s.supply += o.units
	v.positions[o.strategy] += o.units
	v.allocated[o.strategy] += cost
	o.fillPrice = price
	o.settled = cost
}

func fillSell(v *vault, o *order, s *strategy) {
	price := s.quote.bid
	if price < o.limit {
		panic("bid below sell limit")
	}
	proceeds := volume(o.units, price)
	if o.units > v.positions[o.strategy] || proceeds > s.reserve || proceeds > moneyMax-v.balance {
		panic("insufficient units, reserve or available balance capacity")
	}
	v.positions[o.strategy] -= o.units
	s.supply -= o.units
	s.reserve -= proceeds
	v.balance += proceeds
	o.fillPrice = price
	o.settled = proceeds
}
