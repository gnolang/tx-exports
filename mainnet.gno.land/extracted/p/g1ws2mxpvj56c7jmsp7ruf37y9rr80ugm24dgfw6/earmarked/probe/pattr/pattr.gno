package pattr

import "gno.land/p/nt/svg/v0"

func label() *svg.Text {
	e := svg.NewText(1, 2, "x", "#000")
	e.Attr.Style = "font-size:13px"
	return e
}

func Probe() string {
	c := svg.NewCanvas(10, 10)
	c.Append(label())
	return c.String()
}
