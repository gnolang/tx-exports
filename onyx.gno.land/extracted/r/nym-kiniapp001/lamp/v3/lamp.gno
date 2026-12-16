// Package lamp keeps Kini fresh without a server. It posts one job on
// Lamplighter, a scheduler built by another team. Whoever runs it when it is due
// refreshes one fact and is paid from the job's balance.
//
// One fact per run keeps a run cheap: the Lamplighter bot skips jobs that use
// more than 30 million gas. The clock decides whose turn it is, not a counter,
// so a source that fails cannot hold up the others.
package lamp

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
	"gno.land/r/nym-kiniapp001/govern/v3"
	"gno.land/r/nym-kiniapp001/pools/v3"
	"gno.land/r/nym-kiniapp001/sources/v3"
)

const (
	every  = 3 * 60 * 60 // seconds
	reward = 40000       // ugnot
)

var (
	turns = []string{
		"sources validators", "pools gnot-in-gns-pool", "sources registered-names", "pools gns-per-gnot",
		"sources wrapped-gnot", "pools withdrawal-fee-bps", "sources names-open", "pools creation-fee-gns",
		"govern proposals", "pools router-fee-bps", "govern t1-votes", "pools unstaking-fee-bps",
		"govern t2-votes", "pools pool-code", "govern t3-votes", "govern t1-target", "govern names-enforced",
		"govern run-allowlist", "govern code",
	}
	job uint64
)

func init(cur realm) {
	job = registry.Register(cross(cur), "Kini: refresh one fact", 0, every, reward, refresh)
}

func refresh(cur realm, id uint64) error {
	if cur.Previous().PkgPath() != registry.Path() || id != job {
		return errors.New("only the registry can run this, as its own job")
	}
	from, name, _ := strings.Cut(turn(time.Now().Unix()), " ")
	switch from {
	case "sources":
		sources.Report(cross(cur), name)
	case "pools":
		pools.Report(cross(cur), name)
	case "govern":
		govern.Report(cross(cur), name)
	}
	return nil
}

func turn(now int64) string { return turns[now/every%int64(len(turns))] }

// Render shows whose turn it is and how to keep the job going.
func Render(_ string) string {
	at := strings.TrimPrefix(registry.Path(), "gno.land")
	return "# Kini lamp\n\nEvery 3 hours this job refreshes one of the " + strconv.Itoa(len(turns)) + " facts that Kini articles rely on. Anyone can run it when it is due and earn 0.04 GNOT, and anyone can add GNOT to keep it going.\n\n" +
		"- Turn now: **" + turn(time.Now().Unix()) + "**\n" +
		"- Runs left: **" + strconv.FormatInt(registry.Balance(job)/reward, 10) + "**\n\n" +
		"[Run it or fund it on Lamplighter](" + at + ":job/" + strconv.FormatUint(job, 10) + ")\n"
}
