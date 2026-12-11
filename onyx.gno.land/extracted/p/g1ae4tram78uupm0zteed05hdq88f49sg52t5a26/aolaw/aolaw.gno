// Package aolaw: types only (law/v1 for probe7).
package aolaw

type Citizen struct {
	Chips  int64
	AI     bool
	Tenure int64
}

type State struct {
	Close    int64
	Citizens []Citizen
	Params   [4]int64
}

type Transfer struct {
	From, To int
	Amount   int64
}

type Effect struct {
	Transfers []Transfer
}

type Rule func(State) Effect
