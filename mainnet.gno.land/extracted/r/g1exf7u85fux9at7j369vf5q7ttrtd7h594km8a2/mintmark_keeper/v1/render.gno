package mintmark_keeper

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

// Render lists the open jobs and what each one is waiting for.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# MintMark Keeper\n\n")
	b.WriteString("Notes of a MintMark demurrage series lose value over time, and what they lose belongs to the series commons. ")
	b.WriteString("This realm posts that transfer as a [Lamplighter](" + registryURL() + ") job. ")
	b.WriteString("Anyone can run a job that is due and is paid its reward.\n\n")

	if jobs.Size() == 0 {
		b.WriteString("No job is open.\n")
		return b.String()
	}
	jobs.Iterate("", "", func(k string, v any) bool {
		id, _ := strconv.ParseUint(k, 10, 64)
		j := v.(*job)
		sid := strconv.FormatUint(id, 10)
		b.WriteString("## [Job " + sid + "](" + registryURL() + ":job/" + sid + "): sweep `" + j.symbol + "`\n\n")
		b.WriteString("- Pays " + itoa(registry.Reward(id)) + " ugnot per run and holds " + itoa(registry.Balance(id)) + " ugnot\n")
		b.WriteString("- Fails, at no cost to the job, until a run moves at least " + itoa(j.minSweep) + " ugnot\n")
		b.WriteString("- " + status(id) + "\n\n")
		return false
	})
	return b.String()
}

func status(id uint64) string {
	switch {
	case registry.Done(id):
		return "Finished: this job was set to run once"
	case registry.Balance(id) < registry.Reward(id):
		return "Out of oil: [add one run](" + txlink.Realm(registry.Path()).NewLink("Fund").
			AddArgs("id", strconv.FormatUint(id, 10)).
			SetSend(itoa(registry.Reward(id))+registry.Denom).URL() + ")"
	case registry.IsDue(id):
		return "Due now: [run it](" + txlink.Realm(registry.Path()).NewLink("Exec").
			AddArgs("id", strconv.FormatUint(id, 10)).URL() + ")"
	}
	return "Next due at Unix time " + itoa(registry.NextDue(id))
}

func registryURL() string { return strings.TrimPrefix(registry.Path(), "gno.land") }

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
