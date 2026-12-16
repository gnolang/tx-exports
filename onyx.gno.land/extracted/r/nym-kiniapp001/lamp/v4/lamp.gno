// Package lamp keeps Kini fresh without a server. It posts one job on
// Lamplighter, a scheduler built by another team. Whoever runs it when it is due
// refreshes one fact and is paid from the job's balance.
//
// One fact per run keeps a run cheap: the Lamplighter bot skips a run that needs
// more than 30 million gas with its margin of a quarter, about 24 million used.
// GnoSwap facts need more than that when run from here, measured on the testnet,
// so they are left out; readers and Refresh keep them fresh. The clock decides
// whose turn it is, not a counter, so a source that fails cannot hold up the
// others.
package lamp

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
	"gno.land/r/nym-kiniapp001/govern/v4"
	"gno.land/r/nym-kiniapp001/sources/v4"
)

const (
	every   = 3 * 60 * 60 // seconds
	reward  = 40000       // ugnot
	jobName = "Kini: refresh one fact"
)

var (
	turns = []string{
		"sources validators", "govern proposals", "sources registered-names", "govern t1-votes",
		"sources wrapped-gnot", "govern t2-votes", "sources names-open", "govern t3-votes",
		"govern t1-target", "govern names-enforced", "govern run-allowlist", "govern code",
		"govern validator-fee", "govern key-rotation-blocks",
	}
	job uint64

	// owner can stop the job and gets back what is left of its balance. It starts
	// as the Kini wallet, the same on every network.
	owner   = address("g15qvlxrwtsh86nwj5rwzdyyqlaxnkcewnujlzlx")
	offered address
)

func init(cur realm) {
	job = registry.Register(cross(cur), jobName, 0, every, reward, refresh)
}

// Stop cancels the job and sends what is left of its balance to the owner.
func Stop(cur realm) {
	mustOwn(cur.Previous().Address())
	registry.Cancel(cross(cur), job, owner)
}

// Start posts the job again after Stop. Fund it on Lamplighter.
func Start(cur realm) {
	mustOwn(cur.Previous().Address())
	if registry.Exists(job) {
		panic("the job is running already")
	}
	job = registry.Register(cross(cur), jobName, 0, every, reward, refresh)
}

// OfferOwnership lets to become the owner by calling AcceptOwnership, for example
// a multisig. The second step shows that somebody holds that key.
func OfferOwnership(cur realm, to address) {
	mustOwn(cur.Previous().Address())
	offered = to
}

// AcceptOwnership makes the caller the owner, if it was offered to them.
func AcceptOwnership(cur realm) {
	if cur.Previous().Address() != offered {
		panic("the lamp was not offered to you")
	}
	owner, offered = offered, ""
}

func mustOwn(caller address) {
	if caller != owner {
		panic("only the owner of the lamp can do this")
	}
}

func refresh(cur realm, id uint64) error {
	if cur.Previous().PkgPath() != registry.Path() || id != job {
		return errors.New("only the registry can run this, as its own job")
	}
	from, name, _ := strings.Cut(turn(time.Now().Unix()), " ")
	switch from {
	case "sources":
		sources.Report(cross(cur), name)
	case "govern":
		govern.Report(cross(cur), name)
	}
	return nil
}

func turn(now int64) string { return turns[now/every%int64(len(turns))] }

// Render shows whose turn it is and how to keep the job going. The path "json" has
// the same for programs.
func Render(path string) string {
	if path == "json" {
		return `{"job":` + strconv.FormatUint(job, 10) + `,"running":` + strconv.FormatBool(registry.Exists(job)) +
			`,"balance":` + strconv.FormatInt(registry.Balance(job), 10) + `,"reward":` + strconv.Itoa(reward) + `,"every":` + strconv.Itoa(every) +
			`,"next":` + strconv.FormatInt(registry.NextDue(job), 10) + `,"turn":"` + turn(time.Now().Unix()) + `","turns":["` + strings.Join(turns, `","`) + `"]}`
	}
	at := strings.TrimPrefix(registry.Path(), "gno.land")
	if !registry.Exists(job) {
		return "# Kini lamp\n\nThe job is stopped, so nothing refreshes the facts on a schedule. Anyone can still refresh one by hand.\n"
	}
	return "# Kini lamp\n\nEvery 3 hours this job refreshes one of the " + strconv.Itoa(len(turns)) + " facts that Kini articles rely on. Anyone can run it when it is due and earn 0.04 GNOT, and anyone can add GNOT to keep it going.\n\n" +
		"- Turn now: **" + turn(time.Now().Unix()) + "**\n" +
		"- Runs left: **" + strconv.FormatInt(registry.Balance(job)/reward, 10) + "**\n\n" +
		"[Run it or fund it on Lamplighter](" + at + ":job/" + strconv.FormatUint(job, 10) + ")\n"
}
