package cairnlight

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Cairnlight-Bench results. The harness (`cairnlight bench run`) runs a model
// on 20 tasks with and without the cards and the admin posts the totals here,
// with the hash of the results file so the raw logs can be checked against it.
// The realm cannot check the numbers: this is a published report from one
// party, said so on the page.

const (
	maxBenchRuns  = 200
	maxBenchTasks = 1000
	maxModelLen   = 64
)

var benchArms = map[string]bool{"without": true, "cards": true, "cards-heldout": true}

// BenchRun is one model on one arm.
type BenchRun struct {
	ID         uint64
	Model      string
	Arm        string
	GnoVersion string
	Tasks      int
	Passed     int
	LogHash    string // sha256 of the committed results file, hex, or ""
	Height     int64
}

var (
	benchSeq  seqid.ID
	benchRuns = avl.NewTree() // id key -> *BenchRun
)

// PostBench records one run. Only the admin can.
func PostBench(cur realm, model, arm, gnoVersion string, tasks, passed int, logHash string) uint64 {
	return postBench(cur.Previous().Address(), model, arm, gnoVersion, tasks, passed, logHash)
}

func postBench(caller address, model, arm, gnoVersion string, tasks, passed int, logHash string) uint64 {
	if caller != admin {
		panic(fail("only the admin can post benchmark runs"))
	}
	if benchRuns.Size() >= maxBenchRuns {
		panic(fail("the benchmark list is full (" + itoa(maxBenchRuns) + " runs)"))
	}
	if len(model) == 0 || len(model) > maxModelLen {
		panic(fail("a model name is 1 to " + itoa(maxModelLen) + " bytes"))
	}
	for i := 0; i < len(model); i++ {
		c := model[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_' || c == '/' || c == ':') {
			panic(fail("a model name may only hold letters, digits and . - _ / :"))
		}
	}
	if !benchArms[arm] {
		panic(fail("arm must be without, cards or cards-heldout"))
	}
	checkVersion(gnoVersion)
	if tasks < 1 || tasks > maxBenchTasks {
		panic(fail("tasks must be 1 to " + itoa(maxBenchTasks)))
	}
	if passed < 0 || passed > tasks {
		panic(fail("passed must be between 0 and tasks"))
	}
	if logHash != "" {
		if len(logHash) != 64 {
			panic(fail("logHash is a sha256 in hex (64 characters) or empty"))
		}
		for i := 0; i < len(logHash); i++ {
			c := logHash[i]
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				panic(fail("logHash must be lower-case hex"))
			}
		}
	}
	id := uint64(benchSeq.Next())
	benchRuns.Set(idKey(id), &BenchRun{ID: id, Model: model, Arm: arm, GnoVersion: gnoVersion, Tasks: tasks, Passed: passed, LogHash: logHash, Height: runtime.ChainHeight()})
	chain.Emit("BenchPosted", "id", itoa(int(id)), "model", model, "arm", arm, "passed", itoa(passed), "tasks", itoa(tasks))
	return id
}

// GetBenchRun returns a copy of one run.
func GetBenchRun(id uint64) (BenchRun, bool) {
	v := benchRuns.Get(idKey(id))
	if v == nil {
		return BenchRun{}, false
	}
	return *v.(*BenchRun), true
}

// BenchRuns lists runs, oldest first, at most limit.
func BenchRuns(limit int) []BenchRun {
	lim := clampLimit(limit)
	out := []BenchRun{}
	benchRuns.Iterate("", "", func(_ string, v any) bool {
		out = append(out, *v.(*BenchRun))
		return len(out) >= lim
	})
	return out
}

func benchPage() string {
	out := "# Cairnlight-Bench\n\n" +
		"Does a model write working Gno more often when it can look the error up in a card? " +
		"Each task is a broken package with its test; the score is whether `gno test` passes on the model's fix, one try per task. " +
		"Three arms: `without` (no tools), `cards` (the task's own card is in the corpus, so it is close to a lookup) and `cards-heldout` (that card is removed). " +
		"These numbers are posted by the realm's admin from `cairnlight bench run`; the realm cannot check them. The hash is of the committed results file.\n\n"
	runs := BenchRuns(maxListLimit)
	if len(runs) == 0 {
		return out + "No runs posted yet.\n\n" + agentsSection() + link("Back to the front page", "") + "\n"
	}
	out += "| Model | Arm | Passed | Rate | Gno | Results hash |\n|---|---|---|---|---|---|\n"
	for _, r := range runs {
		h := "none"
		if r.LogHash != "" {
			h = r.LogHash[:12]
		}
		out += "| " + inline(r.Model) + " | " + r.Arm + " | " + itoa(r.Passed) + " of " + itoa(r.Tasks) +
			" | " + itoa(r.Passed*100/r.Tasks) + "% | " + inline(r.GnoVersion) + " | " + h + " |\n"
	}
	return out + "\n" + agentsSection() + link("Back to the front page", "") + "\n"
}
