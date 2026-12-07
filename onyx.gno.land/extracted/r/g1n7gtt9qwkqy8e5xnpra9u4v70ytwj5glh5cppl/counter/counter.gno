// Package counter is a toy realm proving the Gnome Tavern toolchain loop:
// deploy to Onyx testnet -> call Inc -> read state back.
// NOTE: Inc is a crossing function (first param `realm`) — only crossing
// functions can be called from outside the realm via MsgCall.
package counter

import "strconv"

var count int

func Inc(_ realm) int {
	count++
	return count
}

func GetCount() int {
	return count
}

func Render(path string) string {
	return "# Counter\n\nCount: " + strconv.Itoa(count) + "\n"
}
