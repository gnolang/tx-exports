package realmparam

var counts = make(map[address]int)

func record(amount int, current realm) {
	caller := current.Previous()
	if !caller.IsUserCall() {
		panic("direct call required")
	}
	counts[caller.Address()] += amount
}

func Add(cur realm, amount int) {
	record(amount, cur)
}

func Count(who address) int {
	return counts[who]
}
