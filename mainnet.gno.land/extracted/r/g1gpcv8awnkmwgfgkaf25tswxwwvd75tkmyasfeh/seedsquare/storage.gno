package seedsquare

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

var (
	nextRoundID   uint64
	nextProjectID uint64
	roundsByID    = avl.NewTree() // key: uint64 -> *Round
	projectsByID  = avl.NewTree() // key: uint64 -> *Project
)

func initStorage() {
	nextRoundID = 0
	nextProjectID = 0
	roundsByID = avl.NewTree()
	projectsByID = avl.NewTree()
}

func idKey(id uint64) string {
	return strconv.FormatUint(id, 10)
}

func mustGetRound(roundID uint64) *Round {
	r, ok := roundsByID.Get(idKey(roundID)).(*Round)
	if !ok {
		panic("round not found")
	}
	return r
}

func mustGetProject(projectID uint64) *Project {
	p, ok := projectsByID.Get(idKey(projectID)).(*Project)
	if !ok {
		panic("project not found")
	}
	return p
}

func saveRound(r *Round) {
	roundsByID.Set(idKey(r.ID), r)
}

func saveProject(p *Project) {
	projectsByID.Set(idKey(p.ID), p)
}
