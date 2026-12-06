// Package hello is our first realm: a tiny guestbook counter.
// It exists to learn the local-dev -> test -> deploy loop before
// the real project (Yonder, a procedural universe) begins.
package hello

import (
	"chain/runtime"
	"strconv"
)

// Top-level variables are saved on-chain after every transaction.
var (
	visits     int
	lastHeight int64
)

// Wave is called by a transaction. "_ realm" marks it as a function
// that other users (or realms) can call and that may change state.
func Wave(_ realm) int {
	visits++
	lastHeight = runtime.ChainHeight()
	return visits
}

// Render draws the realm's web page (Markdown) in gnoweb.
func Render(path string) string {
	out := "# Hello from Yonder\n\n"
	out += "Waves so far: **" + strconv.Itoa(visits) + "**\n\n"
	out += "Current block height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n"
	if visits > 0 {
		out += "Last wave at block " + strconv.FormatInt(lastHeight, 10) + "\n"
	}
	return out
}
