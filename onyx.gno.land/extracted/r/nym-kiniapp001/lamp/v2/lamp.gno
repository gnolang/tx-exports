// Package lamp keeps Kini fresh without a server. It posts two daily jobs on
// Lamplighter, a scheduler built by another team. Whoever runs a job when it is
// due refreshes the facts and is paid from the job's balance.
package lamp

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
	"gno.land/r/nym-kiniapp001/pools/v2"
	"gno.land/r/nym-kiniapp001/sources/v2"
)

const (
	day    = 24 * 60 * 60
	reward = 100000 // ugnot
)

// Two jobs, so that trouble in GnoSwap cannot stop the other facts.
var jobs [2]uint64

func init(cur realm) {
	jobs[0] = registry.Register(cross(cur), "Kini: refresh network facts", 0, day, reward, refreshSources)
	jobs[1] = registry.Register(cross(cur), "Kini: refresh GnoSwap facts", 0, day, reward, refreshPools)
}

func refreshSources(cur realm, id uint64) error {
	if cur.Previous().PkgPath() != registry.Path() || id != jobs[0] {
		return errors.New("only the registry can run this, as its own job")
	}
	sources.Refresh(cross(cur))
	return nil
}

func refreshPools(cur realm, id uint64) error {
	if cur.Previous().PkgPath() != registry.Path() || id != jobs[1] {
		return errors.New("only the registry can run this, as its own job")
	}
	pools.Refresh(cross(cur))
	return nil
}

// Render shows both jobs and how to keep them going.
func Render(_ string) string {
	at := strings.TrimPrefix(registry.Path(), "gno.land")
	out := "# Kini lamp\n\nThese jobs refresh the facts that Kini articles rely on, once a day. Anyone can run a job that is due and earn its reward, and anyone can add GNOT to keep it going.\n\n" +
		"| Job | Runs left | Reward |\n|---|---|---|\n"
	for i, name := range []string{"Network facts", "GnoSwap facts"} {
		id := strconv.FormatUint(jobs[i], 10)
		out += "| [" + name + "](" + at + ":job/" + id + ") | " + strconv.FormatInt(registry.Balance(jobs[i])/reward, 10) + " | 0.1 GNOT |\n"
	}
	return out + "\nScheduling by [Lamplighter](" + at + ").\n"
}
