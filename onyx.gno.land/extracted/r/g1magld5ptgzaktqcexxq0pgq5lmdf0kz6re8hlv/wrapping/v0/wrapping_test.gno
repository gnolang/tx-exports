package wrapping

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestDispatch(t *testing.T) {
	stamp := Dispatch(100)
	uassert.True(t, strings.HasPrefix(stamp, "SNOWBALL-"), "stamp has the dispatch prefix")
	uassert.Equal(t, len("SNOWBALL-")+12, len(stamp))
	uassert.Equal(t, stamp, Dispatch(100))
	uassert.True(t, stamp != Dispatch(101), "different parcels have different seals")
	uassert.True(t, strings.Contains(Render(""), "Help and Eval"), "the source view points to the evaluator")
}
