package hello

// Gnome Tavern PoC: minimal realm to prove the deploy path to Onyx testnet.
// No entry logic yet — just Render + a counter call.
var count int

func Increment(_ realm) int {
	count++
	return count
}

func Render(_ string) string {
	return "hello, gnome tavern!"
}
