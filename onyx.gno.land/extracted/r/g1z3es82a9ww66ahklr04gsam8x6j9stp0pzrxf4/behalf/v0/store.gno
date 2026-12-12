package behalf

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

var (
	grants avl.Tree // zero-padded id -> *Grant
	lastID uint64

	// escrow is the ugnot the realm must hold for all root deposits; every
	// path that sends funds out or releases deposit must lower it.
	escrow int64
)

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func getGrant(id uint64) *Grant {
	v := grants.Get(idKey(id))
	if v == nil {
		return nil
	}
	return v.(*Grant)
}

func mustGrant(id uint64) *Grant {
	g := getGrant(id)
	if g == nil {
		panic("behalf: grant not found")
	}
	return g
}

func putGrant(g *Grant) { grants.Set(idKey(g.ID), g) }

func nextID() uint64 {
	lastID++
	return lastID
}
