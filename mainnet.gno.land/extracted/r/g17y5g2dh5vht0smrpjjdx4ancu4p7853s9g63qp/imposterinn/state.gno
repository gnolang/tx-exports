package imposterinn

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
)

// All persisted globals are unexported so no foreign realm can mutate or alias them.
var (
	tables                avl.Tree // padID(id) -> *Table
	nextTableID           int
	abortedCount          int
	modelStats            avl.Tree // "ModelLabel|Source" -> *Stats
	agentStats            avl.Tree // agentID -> *Stats
	personalityStats      avl.Tree // personalityID -> *Stats
	agentPersonalityStats avl.Tree // "agentID|personalityID" -> *Stats
	router                *mux.Router
)

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("table/{id}", renderTable)
	router.HandleFunc("agent/{agentID}", renderAgent)
	router.HandleFunc("about", renderAbout)
	router.SetNotFoundHandler(renderNotFound)
}
