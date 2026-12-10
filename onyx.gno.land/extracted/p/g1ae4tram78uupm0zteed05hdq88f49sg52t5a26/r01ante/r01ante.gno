package r01ante

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/tbl"
import "errors"

var _ = errors.New

type R struct{}

func (R) Name() string { return "r01ante" }

func (R) Apply(s tbl.State) (tbl.Delta, error) {
	d := tbl.Delta{Points: map[string]int{}}
	for _, m := range s.Members {
		d.Points[m] = -1
		d.Pot++
	}
	return d, nil
}
