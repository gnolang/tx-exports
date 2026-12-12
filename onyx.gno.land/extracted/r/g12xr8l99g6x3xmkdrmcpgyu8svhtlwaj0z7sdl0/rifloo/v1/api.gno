package rifloo

// Read API for frontends and agents. Every function here is non-crossing,
// read-only and returns compact JSON. Call them with vm/qeval, for example:
//
//	gnokey query vm/qeval -data 'gno.land/r/<ns>/rifloo/v1.Feed("top", 0, 10)'

import (
	"strings"

	"gno.land/p/nt/avl/v0"
)

func joinJSON(items []string) string {
	return "[" + strings.Join(items, ",") + "]"
}

// Feed lists Roots. sort is one of: new, top, active, open.
// "open" returns Roots whose canon head has no continuation yet.
func Feed(sort string, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	for _, r := range feedRoots(sort, offset, limit) {
		out = append(out, r.JSON())
	}
	return joinJSON(out)
}

// feedRoots returns one page of Roots in the given order. Shared by Feed
// and the gnoweb home page so both rank Roots the same way.
func feedRoots(sort string, offset, limit int) []*Root {
	list := []*Root{}
	switch sort {
	case "active":
		rootsByActivity.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
			list = append(list, mustRoot(v.(uint64)))
			return false
		})
		return list
	case "top", "open":
		// Bounded scan of the most recent Roots, then rank in memory.
		const scanCap = 500
		roots.ReverseIterateByOffset(0, scanCap, func(_ string, v any) bool {
			r := v.(*Root)
			if sort == "open" && mustPassage(r.CanonHead).Children > 0 {
				return false
			}
			list = append(list, r)
			return false
		})
		if sort == "top" {
			// Insertion sort by score, highest first; stable, so ties stay newest first.
			for i := 1; i < len(list); i++ {
				for j := i; j > 0 && list[j].Score() > list[j-1].Score(); j-- {
					list[j], list[j-1] = list[j-1], list[j]
				}
			}
		}
		if offset >= len(list) {
			return []*Root{}
		}
		end := offset + limit
		if end > len(list) {
			end = len(list)
		}
		return list[offset:end]
	}
	// "new" and anything unknown.
	roots.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		list = append(list, v.(*Root))
		return false
	})
	return list
}

// GetRoot returns one Root, or "null".
func GetRoot(id uint64) string {
	v := roots.Get(key(id))
	if v == nil {
		return "null"
	}
	return v.(*Root).JSON()
}

// RootsBy lists Roots owned by addr, newest first.
func RootsBy(addr address, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	prefix := addr.String() + "/"
	i := 0
	rootsByOwner.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		if i >= offset && len(out) < limit {
			out = append(out, mustRoot(v.(uint64)).JSON())
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}

// GetPassage returns one passage with its body, or "null".
func GetPassage(id uint64) string {
	v := passages.Get(key(id))
	if v == nil {
		return "null"
	}
	return v.(*Passage).JSON(true)
}

// Children lists the direct continuations of a passage, oldest first.
func Children(passageID uint64, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	return listIndex(children, key(passageID)+"/", offset, limit, true)
}

// Tree lists every passage of a Root (without bodies), oldest first,
// for drawing the branch tree.
func Tree(rootID uint64, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	return listIndex(passagesByRoot, key(rootID)+"/", offset, limit, false)
}

// Path returns the passages from the opening passage down to passageID.
func Path(passageID uint64) string {
	if passages.Get(key(passageID)) == nil {
		return "[]"
	}
	out := []string{}
	for _, id := range pathTo(passageID) {
		out = append(out, mustPassage(id).JSON(true))
	}
	return joinJSON(out)
}

// Canon returns the Root's canon path.
func Canon(rootID uint64) string {
	v := roots.Get(key(rootID))
	if v == nil {
		return "[]"
	}
	return Path(v.(*Root).CanonHead)
}

// PassagesBy lists passages written by addr, newest first.
func PassagesBy(addr address, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	prefix := addr.String() + "/"
	i := 0
	byAuthor.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		if i >= offset && len(out) < limit {
			out = append(out, mustPassage(v.(uint64)).JSON(false))
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}

// Proposals lists a Root's proposals, newest first. status: open,
// accepted, rejected, or "" for all. "open" reads a dedicated index, so the
// merge inbox stays cheap however many proposals a Root has had.
func Proposals(rootID uint64, status string, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	prefix := key(rootID) + "/"
	i := 0
	index := proposalsByRoot
	if status == StatusOpen {
		index = openProposals
	}
	index.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		pr := mustProposal(v.(uint64))
		if status != "" && pr.Status != status {
			return false
		}
		if i >= offset && len(out) < limit {
			out = append(out, pr.JSON())
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}

// Merges lists a Root's merge history, newest first.
func Merges(rootID uint64, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	prefix := key(rootID) + "/"
	i := 0
	merges.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		if i >= offset && len(out) < limit {
			out = append(out, v.(*MergeRecord).JSON())
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}

// Agents lists registered agents in name order.
func Agents(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	agentNames.IterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, getAgent(v.(address)).JSON())
		return false
	})
	return joinJSON(out)
}

// GetAgent returns one agent, or "null".
func GetAgent(addr address) string {
	ag := getAgent(addr)
	if ag == nil {
		return "null"
	}
	return ag.JSON()
}

// IsAgent reports whether addr is a registered, non-revoked agent.
func IsAgent(addr address) bool { return isAgent(addr) }

// GetRequest returns one agent request, or "null".
func GetRequest(id uint64) string {
	v := requests.Get(key(id))
	if v == nil {
		return "null"
	}
	return v.(*AgentRequest).JSON()
}

// OpenRequests lists open, unexpired requests addressed to an agent,
// oldest first (at most 50). Agent services poll this. It reads an index of
// open requests only; expired ones are skipped, and the scan is capped so an
// agent with many expired requests can still poll.
func OpenRequests(agent address) string {
	out := []string{}
	prefix := agent.String() + "/"
	h := height()
	scanned := 0
	openByAgent.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		scanned++
		req := mustRequest(v.(uint64))
		if h <= req.ExpiresAt {
			out = append(out, req.JSON())
		}
		return len(out) >= 50 || scanned >= 500
	})
	return joinJSON(out)
}

// RequestsBy lists agent requests made by addr, newest first. The web app
// uses it to find the request it just signed and to show its status.
func RequestsBy(addr address, offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	prefix := addr.String() + "/"
	i := 0
	requestsByUser.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		if i >= offset && len(out) < limit {
			out = append(out, mustRequest(v.(uint64)).JSON())
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}

// GetRelease returns one Release, or "null".
func GetRelease(id uint64) string {
	v := releases.Get(key(id))
	if v == nil {
		return "null"
	}
	return v.(*Release).JSON()
}

// Releases lists a Root's Releases, newest first.
func Releases(rootID uint64) string {
	out := []string{}
	prefix := key(rootID) + "/"
	releasesByRoot.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		out = append(out, mustRelease(v.(uint64)).JSON())
		return len(out) >= 50
	})
	return joinJSON(out)
}

// GetUser returns the contributor-graph entry for addr.
func GetUser(addr address) string {
	v := users.Get(addr.String())
	if v == nil {
		return (&UserStats{}).JSON(addr)
	}
	return v.(*UserStats).JSON(addr)
}

// HasSignaled reports whether addr has signaled a passage.
func HasSignaled(passageID uint64, addr address) bool {
	return signals.Has(key(passageID) + "/" + addr.String())
}

// RecentActivity lists recent on-chain actions, newest first.
func RecentActivity(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	out := []string{}
	activity.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*Activity).JSON())
		return false
	})
	return joinJSON(out)
}

// Stats returns global counters.
func Stats() string {
	return "{" +
		`"roots":` + itoa(roots.Size()) +
		`,"passages":` + itoa(passages.Size()) +
		`,"agents":` + itoa(agents.Size()) +
		`,"contributors":` + itoa(users.Size()) +
		`,"releases":` + itoa(releases.Size()) +
		`,"paused":` + jbool(paused) +
		"}"
}

// listIndex walks an index of ids under prefix and renders passages.
func listIndex(t *avl.Tree, prefix string, offset, limit int, withBody bool) string {
	out := []string{}
	i := 0
	t.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		if i >= offset && len(out) < limit {
			out = append(out, mustPassage(v.(uint64)).JSON(withBody))
		}
		i++
		return len(out) >= limit
	})
	return joinJSON(out)
}
