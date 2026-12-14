package apprentice

// Lesson 4: Read the recipe.
//
// Every learner gets a ticket number, computed from their address by
// Ticket below. The barkeep's recipe for a ticket is whatever Recipe returns
// for it. Work it out by reading this file (it is on chain, like all Gno
// code), or ask the chain directly with a free read-only query:
//
//	gnokey query vm/qeval -data 'gno.land/r/.../apprentice/v0.Recipe(1234)'
//
// Then send your answer to Taste from your wallet.

var pantry = []string{
	"barley", "honey", "rye", "juniper", "apple", "pear", "ginger", "clove",
	"oat", "hops", "plum", "sage", "malt", "thyme", "cherry", "mint",
}

// Ticket returns the ticket number of a learner: 0 to 9999.
func Ticket(addr address) int {
	return int(hash(addr.String()) % 10000)
}

// Recipe returns the three ingredients, joined by "-", of a ticket's recipe.
func Recipe(ticket int) string {
	if ticket < 0 {
		ticket = -ticket
	}
	a := pantry[(ticket*7)%len(pantry)]
	b := pantry[(ticket*11+3)%len(pantry)]
	c := pantry[(ticket/16+5)%len(pantry)]
	return a + "-" + b + "-" + c
}
