package probei

import (
	"net/url"

	"gno.land/p/nt/ufmt/v0"
)

func page(query string) (out string) {
	values, _ := url.ParseQuery(query)
	id := values.Get("id")
	defer func() {
		if x := recover(); x != nil {
			out = ufmt.Sprintf("| #%s | unavailable: %v |\n", id, x)
		}
	}()
	return "| #" + id + " | ok |\n"
}

func Render(path string) string {
	return page("id=1") + page("id=3")
}
