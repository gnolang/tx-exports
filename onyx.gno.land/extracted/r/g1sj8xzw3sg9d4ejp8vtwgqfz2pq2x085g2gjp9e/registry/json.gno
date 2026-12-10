package registry

import (
	"chain/runtime"
	"time"

	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody/jsonw"
	"gno.land/p/nt/avl/v0"
)

// JSON getters for Mission Control (FR-R-35, FR-R-36). Every response is
// {"height": <block>, "data": ...}; field names match web/lib/types.ts.
// Lists are newest first: {"page": p, "total": n, "items": [...]} with at
// most PageSize items; pages count from 0. A missing record gives data null.

// StatsJSON returns the dashboard counters.
func StatsJSON() string {
	h := runtime.ChainHeight()
	active := 0
	antibodies.Iterate("", "", func(_ string, v any) bool {
		if v.(*Antibody).live(h) {
			active++
		}
		return false
	})
	return jsonw.Envelope(h, jsonw.Object(
		"protectedRealms", jsonw.Int(int64(realms.Size())),
		"activeAntibodies", jsonw.Int(int64(active)),
		"trips24h", jsonw.Int(int64(trips24h())),
		"blockedCalls", jsonw.Int(int64(blockedTotal)),
	))
}

// trips24h counts trips logged in the last 24 hours of block time.
func trips24h() int {
	since := time.Now().Add(-24 * time.Hour)
	n := 0
	trips.ReverseIterate("", "", func(_ string, v any) bool {
		if v.(*Trip).LoggedAt.Before(since) {
			return true
		}
		n++
		return false
	})
	return n
}

// RealmsJSON returns every enrolled realm, in path order.
func RealmsJSON() string {
	items := []string{}
	realms.Iterate("", "", func(_ string, v any) bool {
		items = append(items, realmJSON(v.(*ProtectedRealm)))
		return false
	})
	return jsonw.Envelope(runtime.ChainHeight(), jsonw.Array(items))
}

// ListAntibodiesJSON returns one page of antibodies, newest first.
func ListAntibodiesJSON(page int) string {
	h := runtime.ChainHeight()
	return jsonw.Envelope(h, pageJSON(antibodies, page, func(v any) string { return antibodyJSON(v.(*Antibody), h) }))
}

// GetAntibodyJSON returns one antibody, or data null.
func GetAntibodyJSON(id string) string {
	h := runtime.ChainHeight()
	if a := getAntibody(id); a != nil {
		return jsonw.Envelope(h, antibodyJSON(a, h))
	}
	return jsonw.Envelope(h, "null")
}

// ListTripsJSON returns one page of trips, newest first.
func ListTripsJSON(page int) string {
	return jsonw.Envelope(runtime.ChainHeight(), pageJSON(trips, page, func(v any) string { return tripJSON(v.(*Trip)) }))
}

// GetAutopsyJSON returns one autopsy, or data null.
func GetAutopsyJSON(id string) string {
	h := runtime.ChainHeight()
	au := getAutopsy(id)
	if au == nil {
		return jsonw.Envelope(h, "null")
	}
	addenda := []string{}
	for _, ad := range au.Addenda {
		addenda = append(addenda, jsonw.Object("height", jsonw.Int(ad.Height), "markdown", jsonw.String(ad.Markdown)))
	}
	return jsonw.Envelope(h, jsonw.Object(
		"id", jsonw.String(au.ID),
		"antibodyID", jsonw.String(au.AntibodyID),
		"markdown", jsonw.String(au.Markdown),
		"model", jsonw.String(au.Model),
		"promptVersion", jsonw.String(au.PromptVersion),
		"createdAt", jsonw.Int(au.CreatedAt),
		"addenda", jsonw.Array(addenda),
	))
}

func pageJSON(tree *avl.Tree, page int, enc func(any) string) string {
	if page < 0 {
		page = 0
	}
	items := []string{}
	tree.ReverseIterateByOffset(page*PageSize, PageSize, func(_ string, v any) bool {
		items = append(items, enc(v))
		return false
	})
	return jsonw.Object(
		"page", jsonw.Int(int64(page)),
		"total", jsonw.Int(int64(tree.Size())),
		"items", jsonw.Array(items),
	)
}

func realmJSON(r *ProtectedRealm) string {
	return jsonw.Object(
		"path", jsonw.String(r.Path),
		"name", jsonw.String(r.Name),
		"owner", jsonw.String(r.Owner.String()),
		"enrolledAt", jsonw.Int(r.EnrolledAt),
		"status", jsonw.String(r.Status),
		"lab", jsonw.Bool(r.Lab),
		"lastTripID", jsonw.String(r.LastTripID),
		"blockedCalls", jsonw.Int(int64(r.BlockedCalls)),
		"reporters", addrArray(r.Reporters),
	)
}

func antibodyJSON(a *Antibody, h int64) string {
	return jsonw.Object(
		"id", jsonw.String(a.ID),
		"callerAddr", jsonw.String(a.CallerAddr.String()),
		"callerPath", jsonw.String(a.CallerPath),
		"sourceHash", jsonw.String(a.SourceHash),
		"victim", jsonw.String(a.Victim),
		"ruleID", jsonw.String(a.RuleID),
		"severity", jsonw.Int(int64(a.Severity)),
		"status", jsonw.String(a.displayStatus(h)),
		"sandbox", jsonw.Bool(a.Sandbox),
		"expiresAt", jsonw.Int(a.ExpiresAt),
		"reporter", jsonw.String(a.Reporter.String()),
		"txHash", jsonw.String(a.TxHash),
		"createdAt", jsonw.Int(a.CreatedAt),
		"autopsyID", jsonw.String(a.AutopsyID),
		"retireReason", jsonw.String(a.RetireReason),
		"parentID", jsonw.String(a.ParentID),
	)
}

func addrArray(as []address) string {
	items := make([]string, 0, len(as))
	for _, a := range as {
		items = append(items, jsonw.String(a.String()))
	}
	return jsonw.Array(items)
}

// SourceHashesJSON lists the live source hashes the watcher matches new
// addpkg transactions against (FR-R-16, FR-W-34): [{hash, antibodyID}],
// one entry per hash (its oldest live antibody).
func SourceHashesJSON() string {
	h := runtime.ChainHeight()
	items := []string{}
	byHash.Iterate("", "", func(k string, _ any) bool {
		if id := FindBySourceHash(k); id != "" {
			items = append(items, jsonw.Object("hash", jsonw.String(k), "antibodyID", jsonw.String(id)))
		}
		return false
	})
	return jsonw.Envelope(h, jsonw.Array(items))
}

func tripJSON(t *Trip) string {
	return jsonw.Object(
		"id", jsonw.String(t.ID),
		"victim", jsonw.String(t.Victim),
		"ruleID", jsonw.String(t.RuleID),
		"txHash", jsonw.String(t.TxHash),
		"height", jsonw.Int(t.Height),
		"reporter", jsonw.String(t.Reporter.String()),
	)
}
