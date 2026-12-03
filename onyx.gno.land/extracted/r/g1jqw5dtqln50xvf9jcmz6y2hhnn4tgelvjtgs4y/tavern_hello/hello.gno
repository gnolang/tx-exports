// Package hello is a minimal hello-world realm used to prove the
// Gnome Tavern deploy pipeline end-to-end on the Onyx testnet.
package tavern_hello

import (
	"strconv"
	"strings"
)

var (
	greetings int
	lastGreeter string
)

// Greet records a greeting and returns the running total.
func Greet(cur realm, name string) string {
	greetings++
	lastGreeter = name
	return "hello, " + name + "!"
}

// Render is the realm's public page on gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Hello\n\n")
	b.WriteString("Fondasi Gnome Tavern: realm ini bukti jalur deploy ke testnet Onyx jalan.\n\n")
	b.WriteString("- Total sapaan: " + strconv.Itoa(greetings) + "\n")
	if lastGreeter != "" {
		b.WriteString("- Penyapa terakhir: " + lastGreeter + "\n")
	}
	b.WriteString("\nPanggil fungsi `Greet(name)` untuk menyapa.\n")
	return b.String()
}
