package tavernping

import "strconv"

// Trivial realm for proving the Onyx deploy pipeline (day 1-3).
// One state variable (count), one mutating function (Ping), one reader (Count).
var count int

func init() {
	count = 0
}

// Ping increments the counter and returns "pong".
func Ping() string {
	count++
	return "pong"
}

// Count returns the current counter value.
func Count() int {
	return count
}

// Render renders the realm state for gnoweb.
func Render(path string) string {
	return "tavernping is alive. counter: " + strconv.Itoa(count) + "\n"
}
