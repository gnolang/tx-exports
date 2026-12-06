// Package well is the Riddle Well: answer its riddle to earn the Well Token.
// It sits under the Echo Cellar and can hear it — rooms can read each other.
package well

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/echo"
)

// The answer is stored as a hash so that reading Render output does not
// spoil it. (The source is public; this is a riddle, not a vault.)
const answerHash = "39ee4551970726c324df4ea3bf0760fe4ff35252340bfba7b1d4564454f9ccce"

type well struct{}

var solvers int

func (well) Look(v *undercroft.Visit) string {
	s := "A round well with no water, only a voice at the bottom. It asks:\n\n" +
		"_The more you take from me, the bigger I grow. What am I?_\n\n"
	if v.Has(Token()) {
		s += "The voice remembers you and says nothing more."
	} else {
		s += "Say **answer** and your guess."
	}
	if heard := echo.Last(); heard != "" {
		s += "\n\nFrom the cellar above, an echo drips down the shaft: “" + heard + "”"
	}
	return s + "\n\n_" + strconv.Itoa(solvers) + " have answered correctly._"
}

func (well) Act(v *undercroft.Visit, verb, arg string) string {
	if verb != "answer" && verb != "say" {
		return "The well only listens to answers. Try **answer** with one word."
	}
	if v.Has(Token()) {
		return "“You have already answered,” says the well, a little smug."
	}
	if hash(normalize(arg)) != answerHash {
		return "“No,” says the well. Something drips. “Think about the people who dig.”"
	}
	solvers++
	v.Give("token", 1)
	v.Say("A smooth stone token rises up the shaft on a thread of air and lands in your palm.")
	return "“Yes,” says the well, and for a moment it sounds pleased."
}

func (well) Verbs() []string { return []string{"answer"} }

func normalize(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	for _, p := range []string{"a ", "an ", "the "} {
		s = strings.TrimPrefix(s, p)
	}
	return strings.Trim(s, " .!?\"'")
}

func hash(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// ID is this room's number in the Undercroft.
var ID int

// Token is the full id of the Well Token.
func Token() string {
	return undercroft.ItemID("gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft/rooms/well", "token")
}

func init(cur realm) {
	ID = undercroft.Dig(cross(cur), 0, -2, "Riddle Well", "A dry well that asks one question.", well{})
	undercroft.DefineItem(cross(cur), "token", "Well Token", "🔘", "Given by the Riddle Well to those who answer.")
}
