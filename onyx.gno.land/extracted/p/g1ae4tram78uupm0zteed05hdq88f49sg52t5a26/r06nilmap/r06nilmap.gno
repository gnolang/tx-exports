package r06nilmap

import "gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/tbl"
import "errors"

var _ = errors.New

type R struct{}

func (R) Name() string { return "r06nilmap" }

func (R) Apply(s tbl.State) (tbl.Delta, error) {
	var m map[string]int
	m["x"] = 1
	return tbl.Delta{}, nil
}
