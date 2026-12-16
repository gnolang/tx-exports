package svgp

import "gno.land/p/nt/svg/v0"

func Probe() string {
	return svg.NewCanvas(1, 1).String()
}
