package treasury

import (
	rf "gno.land/p/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable"
)

// Fixed initial conditions of the paper. Only the parameters below are
// open to readers; these are part of the model's stated assumptions.
const (
	Horizon        = 48         // months simulated
	StartTokens    = 40_000_000 // tokens held by the treasury
	StartPrice6    = 250_000    // token price in micro-USD ($0.25)
	StartUsers     = 20_000     // active users at month 0
	VolumePerUser  = 2_000      // USD of protocol volume per user per month
	MaxUsers       = 5_000_000  // addressable market: users saturate here
	price6         = 1_000_000  // micro-USD per USD
)

var specs = []rf.ParamSpec{
	{Key: "growth", Label: "User growth", Unit: "%/mo", Help: "new users per month, as % of current users", Default: 6, Min: 0, Max: 15, Step: 1},
	{Key: "churn", Label: "User churn", Unit: "%/mo", Help: "users lost per month, as % of current users", Default: 3, Min: 0, Max: 12, Step: 1},
	{Key: "inflation", Label: "Token inflation", Unit: "%/yr", Help: "new token emissions; dilutes the price", Default: 8, Min: 0, Max: 40, Step: 1},
	{Key: "fee", Label: "Protocol fee", Unit: "bps", Help: "fee taken on volume, paid to the treasury", Default: 30, Min: 5, Max: 100, Step: 5},
	{Key: "grants", Label: "Grant budget", Unit: "k$/mo", Help: "USD spent on grants every month, paid by selling tokens", Default: 150, Min: 50, Max: 400, Step: 10},
	{Key: "elasticity", Label: "Price sensitivity", Unit: "x0.1", Help: "how strongly price follows net user growth (5 = 0.5x)", Default: 5, Min: 0, Max: 10, Step: 1},
}

// Model is the treasury model. It has no state: the paper is the code.
type Model struct{}

func (Model) Params() []rf.ParamSpec { return specs }

// Simulate runs the model month by month. All amounts are integers: USD in
// whole dollars, price in micro-USD, rates in basis points (1/100 of a %).
// Every multiplication goes through rf.MulDiv, which panics on overflow.
//
// Each month:
//
//	netGrowth = growth - churn                          (bps)
//	users     = clamp(users * (1 + netGrowth), 0, MaxUsers)
//	fees      = users * VolumePerUser * fee             (USD)
//	priceMove = elasticity/10 * netGrowth - inflation/12   (bps)
//	price     = max(price * (1 + priceMove), 1 micro-USD)
//	tokens   += (fees - grants) / price                 (sell tokens to pay grants, buy with fees)
//
// The run halts in the month the treasury cannot pay its grants.
func (Model) Simulate(p rf.Params) rf.Result {
	growthBps := p.Get("growth") * 100
	churnBps := p.Get("churn") * 100
	inflBps := p.Get("inflation") * 100
	fee := p.Get("fee")
	grantsUSD := p.Get("grants") * 1_000
	elasticity := p.Get("elasticity")

	users := int64(StartUsers)
	price := int64(StartPrice6)
	tokens := int64(StartTokens)

	var vUSD, vTokens, vPrice, vUsers, vFees, vGrants []int64
	halted := 0
	for m := 1; m <= Horizon; m++ {
		net := growthBps - churnBps
		users = rf.Clamp(users+rf.MulDiv(users, net, 10_000), 0, MaxUsers)
		fees := rf.MulDiv(users*VolumePerUser, fee, 10_000)
		move := rf.MulDiv(elasticity, net, 10) - inflBps/12
		price = price + rf.MulDiv(price, move, 10_000)
		if price < 1 {
			price = 1
		}
		tokens += rf.MulDiv(fees-grantsUSD, price6, price)
		if tokens <= 0 {
			tokens = 0
			halted = m
		}
		vUSD = append(vUSD, rf.MulDiv(tokens, price, price6))
		vTokens = append(vTokens, tokens)
		vPrice = append(vPrice, price)
		vUsers = append(vUsers, users)
		vFees = append(vFees, fees)
		vGrants = append(vGrants, grantsUSD)
		if halted > 0 {
			break
		}
	}
	return rf.Result{
		StepName: "month",
		Halted:   halted,
		Series: []rf.Series{
			{Key: "value", Label: "Treasury value", Unit: "$", Values: vUSD},
			{Key: "tokens", Label: "Treasury tokens", Values: vTokens},
			{Key: "price", Label: "Token price", Unit: "$", Scale: price6, Decimals: 3, Values: vPrice},
			{Key: "users", Label: "Active users", Values: vUsers},
			{Key: "fees", Label: "Fees", Unit: "$/mo", Values: vFees},
			{Key: "grants", Label: "Grants", Unit: "$/mo", Values: vGrants},
		},
	}
}

// StartValue is the treasury's starting value in USD ($10,000,000).
const StartValue = StartTokens * StartPrice6 / price6

func (Model) Claims() []rf.Claim {
	return []rf.Claim{
		{
			ID:        "C1",
			Title:     "36-month runway",
			Statement: "The treasury can pay its grant budget every month for at least 36 months.",
			Check: func(r rf.Result) rf.Verdict {
				if r.Halted > 0 && r.Halted <= 36 {
					return rf.Verdict{Step: r.Halted, Detail: "the treasury runs out of money in month " + itoa(r.Halted)}
				}
				if r.Halted > 0 {
					return rf.Verdict{Holds: true, Detail: "runway of " + itoa(r.Halted-1) + " months"}
				}
				return rf.Verdict{Holds: true, Detail: "funded for all " + itoa(Horizon) + " simulated months"}
			},
		},
		{
			ID:        "C2",
			Title:     "No crash in year 1",
			Statement: "During the first 12 months the treasury's dollar value never falls below 20% of its starting value ($2,000,000).",
			Check: func(r rf.Result) rf.Verdict {
				v := r.Values("value")
				for i := 0; i < 12; i++ {
					if i >= len(v) { // halted: treasury empty
						return rf.Verdict{Step: len(v), Detail: "the treasury is empty in month " + itoa(len(v))}
					}
					if v[i]*5 < StartValue {
						return rf.Verdict{Step: i + 1, Detail: "value falls to $" + rf.FormatFixed(v[i], 1, 0) +
							" (" + itoa(int(v[i]*100/StartValue)) + "% of start) in month " + itoa(i+1)}
					}
				}
				low := v[0]
				for i := 1; i < 12; i++ {
					if v[i] < low {
						low = v[i]
					}
				}
				return rf.Verdict{Holds: true, Detail: "year-1 low is $" + rf.FormatFixed(low, 1, 0) + " (" + itoa(int(low*100/StartValue)) + "% of start)"}
			},
		},
		{
			ID:        "C3",
			Title:     "Self-sustaining by month 24",
			Statement: "In month 24, protocol fees alone cover the monthly grant budget.",
			Check: func(r rf.Result) rf.Verdict {
				fees, grants := r.Values("fees"), r.Values("grants")
				if len(fees) < 24 {
					return rf.Verdict{Step: len(fees), Detail: "the treasury is empty before month 24"}
				}
				f, g := fees[23], grants[23]
				if f < g {
					return rf.Verdict{Step: 24, Detail: "month-24 fees of $" + rf.FormatFixed(f, 1, 0) + " cover only " +
						itoa(int(f*100/g)) + "% of $" + rf.FormatFixed(g, 1, 0) + " in grants"}
				}
				return rf.Verdict{Holds: true, Detail: "month-24 fees of $" + rf.FormatFixed(f, 1, 0) + " cover " + itoa(int(f*100/g)) + "% of grants"}
			},
		},
	}
}

func itoa(i int) string { return rf.FormatFixed(int64(i), 1, 0) }
