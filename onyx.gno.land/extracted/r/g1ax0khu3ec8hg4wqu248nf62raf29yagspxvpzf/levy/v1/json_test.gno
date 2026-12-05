package levy

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestJSON(cur realm, t *testing.T) {
	reset()
	uassert.Equal(t, "[]", ListJSON())
	id := newFunded(cur, t)
	invoice(cur, id, `INV "1"`, 40*gn)
	s := LevyJSON(id)
	uassert.True(t, strings.HasPrefix(s, `{"id":1,"title":"Transformer for Ekpan Close","status":"funded"`))
	uassert.True(t, strings.Contains(s, `"ref":"INV \"1\""`))
	uassert.True(t, strings.Contains(s, `"logHead":"`+LogHead(id)+`"}`))
	uassert.True(t, strings.HasPrefix(ListJSON(), `[{"id":1,`))
}
