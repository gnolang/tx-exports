// Tavern Ledger: an on-chain guestbook and round counter for a tavern.
// Guests sign the ledger, keepers log rounds served, and Render shows
// the live board. All state lives in this realm on Gno.land.
package tavernledger

import "strconv"

var guests []string
var notes []string
var rounds int
var keeper string

func init() {
	keeper = "g10q7hy8my2amuafvp24zjpvf9aes6edx7l4swqg"
	guests = append(guests, "innkeeper")
	notes = append(notes, "the tavern is open")
}

// Sign adds a guest and a short note to the ledger.
func Sign(_ realm, name string, note string) int {
	if name == "" {
		name = "anonymous guest"
	}
	if note == "" {
		note = "was here"
	}
	guests = append(guests, name)
	notes = append(notes, note)
	return len(guests)
}

// Serve logs one round served at the tavern.
func Serve(_ realm) int {
	rounds++
	return rounds
}

// Stats returns guest count and rounds served.
func Stats() string {
	return "guests=" + strconv.Itoa(len(guests)) + " rounds=" + strconv.Itoa(rounds)
}

func Render(path string) string {
	out := "# Tavern Ledger\n\n"
	out += "An on-chain guestbook and round counter, live on Gno.land.\n\n"
	out += "- Guests signed: " + strconv.Itoa(len(guests)) + "\n"
	out += "- Rounds served: " + strconv.Itoa(rounds) + "\n"
	out += "- Keeper: " + keeper + "\n\n"
	out += "## Guestbook\n\n"
	for i := 0; i < len(guests); i++ {
		out += "- **" + guests[i] + "**: " + notes[i] + "\n"
	}
	out += "\nCall Sign(name, note) to sign, Serve() to log a round.\n"
	return out
}
