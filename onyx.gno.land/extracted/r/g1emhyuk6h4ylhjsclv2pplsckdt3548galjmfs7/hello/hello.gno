package hello

import "strconv"

// TavernHello is a minimal stateful realm: a counter with a greeting.
// It proves the full toolchain path: gno fmt/lint/test -> gnokey addpkg -> on-chain call.
var count int

func Render(path string) string {
	return "Hello from the Tavern! Count: " + strconv.Itoa(count) + "\n"
}

func Increment() {
	count++
}

func GetCount() int {
	return count
}
