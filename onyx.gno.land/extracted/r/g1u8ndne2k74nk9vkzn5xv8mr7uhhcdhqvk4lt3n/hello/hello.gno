package hello

import "strconv"

// count is persisted to chain state after each transaction.
var count int

// Increment is a crossing function: calling it via gnokey maketx call
// bumps the counter by one and returns the new value.
func Increment(_ realm) int {
	count++
	return count
}

// Count returns the current counter value without changing state.
func Count() int {
	return count
}

// Render is what gnoweb displays for this realm. It returns Markdown.
func Render(path string) string {
	return "# Hello from Gnome Tavern\n\n" +
		"This realm was deployed to the Gno.land Onyx testnet as a toolchain pipeline proof.\n\n" +
		"**Count:** " + strconv.Itoa(count) + "\n\n" +
		"Call `Increment` from the Actions tab (or via gnokey) to bump the counter, then reload this page.\n"
}
