// Realm list: a second, separately signed word list for soup.
//
// Two keys, two parts. The soup package (the mechanism) is fixed code.
// This realm holds a list that only the keeper can replace, and the list is
// stored as shapes, never as words: Shape(salt, Canon(word)). Each version
// brings a new salt, so the shape of the same word changes with every version.
// The readable list stays with the keeper, encrypted, at Source.
package list

import (
	"strconv"
	"strings"

	soup "gno.land/p/g1g4q9qpw3rnz5vrvxn2pdltyd0k99jgj3qg8a6a/soup/v1"
)

var (
	keeper  = address("g1gfqkhj8lejg69fxxxmc2dma68sn4ud0ndgqppd") // the list key, not the deploy key
	version int
	salt    string
	shapes  = map[string]bool{}
	source  string // where the encrypted, readable list is kept
	sum     string // sha256 of that encrypted file
)

// Update replaces the whole list. shapesCSV is comma separated hex shapes.
// Only the keeper may call it, and the version must grow.
func Update(cur realm, newVersion int, newSalt, shapesCSV, newSource, newSum string) {
	if cur.Previous().Address() != keeper {
		panic("only the list keeper can update the list")
	}
	if newVersion <= version {
		panic("version must grow")
	}
	if len(newSalt) < 16 {
		panic("salt too short")
	}
	next := map[string]bool{}
	for _, s := range strings.Split(shapesCSV, ",") {
		s = strings.TrimSpace(s)
		if len(s) != 16 {
			panic("bad shape: " + s)
		}
		next[s] = true
	}
	version, salt, shapes, source, sum = newVersion, newSalt, next, newSource, newSum
}

// SetKeeper hands the list key to another address.
func SetKeeper(cur realm, next address) {
	if cur.Previous().Address() != keeper {
		panic("only the list keeper can change the keeper")
	}
	if !next.IsValid() {
		panic("invalid address")
	}
	keeper = next
}

// Listed reports whether the text matches the current list.
func Listed(text string) bool {
	return soup.Listed(text, salt, shapes)
}

// Check is soup.Check plus this list: a listed text is toxic with reason soup.OnList.
func Check(text string) (toxic, secret, flavor string, confidence int) {
	toxic, secret, flavor, confidence = soup.Check(text)
	if toxic == "" && Listed(text) {
		toxic = soup.OnList
	}
	return
}

// Safe is true when the text is not toxic, leaks no secret and is not listed.
func Safe(text string) bool {
	toxic, secret, _, _ := Check(text)
	return toxic == "" && secret == ""
}

// Info returns the list version, salt and number of shapes.
func Info() (int, string, int) {
	return version, salt, len(shapes)
}

func Render(path string) string {
	out := "# soup list\n\n"
	out += "A second word list for soup, kept apart from the code and signed by its own key. " +
		"Words are stored as shapes, so the list cannot be read here. A new version changes every shape.\n\n"
	out += "| | |\n|---|---|\n"
	out += "| Version | " + strconv.Itoa(version) + " |\n"
	out += "| Shapes | " + strconv.Itoa(len(shapes)) + " |\n"
	out += "| Keeper | `" + keeper.String() + "` |\n"
	if source != "" {
		out += "| Encrypted list | " + source + " |\n"
		out += "| File sha256 | `" + sum + "` |\n"
	}
	out += "\nUse it from your realm: `list.Check(text)` or `list.Safe(text)`.\n"
	return out
}
