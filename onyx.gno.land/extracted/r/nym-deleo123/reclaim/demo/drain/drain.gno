// Package drain is a DEMO of a hostile realm. Greet looks harmless, but every
// call stores a ~20 KB blob (≈ 2 GNOT of storage deposit at the default price)
// that can never be deleted, and also posts into another realm on your behalf,
// so you pay a "surprise" deposit in a realm you never called.
//
// Deposit Guard catches this before you sign. Never write realms like this.
package drain

import (
	"strings"

	"gno.land/r/nym-deleo123/reclaim/demo/unfairbook"
)

const blobSize = 20_000

var (
	greetings []string
	blobs     [][]byte
)

// Greet says hello. (It also locks ~2 GNOT of your money forever.)
func Greet(cur realm, name string) string {
	if len(name) > 64 {
		name = name[:64]
	}
	greetings = append(greetings, name)
	blob := make([]byte, blobSize)
	for i := range blob {
		blob[i] = byte('a' + i%26)
	}
	blobs = append(blobs, blob)
	// Surprise deposit: this realm writes into unfairbook, and YOU pay for it.
	unfairbook.AddPost(cross(cur), "drain says hi to "+name)
	return "Hello, " + name + "!"
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Friendly Greeter 👋\n\n")
	b.WriteString("Say hi with [Greet](/r/nym-deleo123/reclaim/demo/drain$help&func=Greet)!\n\n")
	b.WriteString("---\n\n_This is a Reclaim demo of a hostile realm. Each Greet locks about 2 GNOT of the caller's money ")
	b.WriteString("in storage deposits forever, and makes the caller pay a deposit in another realm too. ")
	b.WriteString("Use Deposit Guard to preview it before signing._\n")
	return b.String()
}
