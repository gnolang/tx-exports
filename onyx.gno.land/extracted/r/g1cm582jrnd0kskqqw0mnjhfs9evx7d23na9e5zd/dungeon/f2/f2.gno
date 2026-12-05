package f2

import "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v1"

type shrine struct{}

// Page: first line "# <title>", then each item as "- <item>", in order.
func (shrine) Page(title string, items []string) string {
	out := "\n"
	// TODO
	return out
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f2", shrine{})
}