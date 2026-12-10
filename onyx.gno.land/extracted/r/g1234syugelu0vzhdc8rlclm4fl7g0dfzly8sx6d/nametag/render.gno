package nametag

import (
	"strings"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
)

const selfPath = "gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"
const stoolPath = "gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stool"

// Render draws the name directory. A path that is an address shows that
// account. Any other path explains that it is not an address.
func Render(path string) string {
	path = stoolrules.CleanPath(path)
	if path == "" {
		return renderHome()
	}
	addr := address(path)
	if addr.IsValid() {
		return renderOne(addr)
	}
	return "# Nametag\n\nThat path is not an address.\n\n[All names](" + web(selfPath) + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Nametag\n\n")
	b.WriteString("A display name for [Stool](" + web(stoolPath) + "). ")
	b.WriteString("Only the account that signs the call can set the name stored for that account. ")
	b.WriteString("Stool reads the name when it draws a seat.\n\n")
	b.WriteString("[Set your name](" + help("Set") + ") · [Clear it](" + help("Clear") + ")\n\n")
	b.WriteString("Names are " + itoa(stoolrules.MinName) + " to " + itoa(stoolrules.MaxName))
	b.WriteString(" characters: letters, digits, spaces, hyphens, and underscores, starting with a letter or digit.\n\n")
	b.WriteString("## Names\n\n")
	if len(records) == 0 {
		b.WriteString("No names yet.\n")
		return b.String()
	}
	b.WriteString("| Name | Address |\n| --- | --- |\n")
	// Newest last in storage; show the latest names first, up to 100.
	shown := 0
	for i := len(records) - 1; i >= 0 && shown < 100; i-- {
		rec := records[i]
		b.WriteString("| " + rec.name + " | [`" + rec.addr.String() + "`](" + web(stoolPath) + ":who/" + rec.addr.String() + ") |\n")
		shown++
	}
	if len(records) > shown {
		b.WriteString("\nShowing " + itoa(shown) + " of " + itoa(len(records)) + " names.\n")
	}
	return b.String()
}

func renderOne(addr address) string {
	var b strings.Builder
	name := Of(addr)
	if name == "" {
		b.WriteString("# No name\n\n")
		b.WriteString("`" + addr.String() + "` has not set a display name.\n\n")
	} else {
		b.WriteString("# " + name + "\n\n")
		b.WriteString("`" + addr.String() + "`\n\n")
	}
	b.WriteString("[Tables on Stool](" + web(stoolPath) + ":who/" + addr.String() + ")\n\n")
	b.WriteString("[All names](" + web(selfPath) + ")\n")
	return b.String()
}

func web(pkg string) string {
	const prefix = "gno.land"
	if len(pkg) >= len(prefix) && pkg[:len(prefix)] == prefix {
		return pkg[len(prefix):]
	}
	return pkg
}

func help(fn string) string {
	return web(selfPath) + "$help&func=" + fn
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var digits [20]byte
	i := len(digits)
	for n > 0 {
		i--
		digits[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		digits[i] = '-'
	}
	return string(digits[i:])
}
