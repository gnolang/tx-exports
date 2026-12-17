// Package agreement is the starter pattern: a named fulfiller reports a measured
// value against a clause, and the realm decides. It makes no model call, fetches
// nothing, holds no key and moves no value — the decision is deterministic and
// the whole point is that a stranger can watch it happen.
package agreement

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/evidence"
	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/schedule"
)

const clause = "Accept the report if the measured value is at most 100."

const limit = 100

type Job struct {
	ID        int
	State     string
	Key       string
	Requester address
	Fulfiller address
	Deadline  int64
	Observed  int
	Answer    string
	// Payload binds the reported answer to the digest the reporter read, so a later reader can ask
	// whether the answer it is looking at is the one that was accepted.
	Payload evidence.Claim
	// Decision is the same decision as a schedule transition: due the moment the job is opened,
	// fired once when the report is recorded, and able to say how many windows the job waited.
	Decision schedule.Transition
}

var jobs []Job
var lastID int
var accepted int

func indexOf(id int) int {
	for i := 0; i < len(jobs); i++ {
		if jobs[i].ID == id {
			return i
		}
	}
	panic("unknown request id")
}

func requireUserCall(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("caller must be the transaction signer")
	}
	return caller.Address()
}

// Request opens a job and names the only address that may fulfill it.
func Request(cur realm, key string, fulfiller string, deadlineBlocks int) int {
	requester := requireUserCall(cur)
	if len(key) > 64 {
		panic("invalid key")
	}
	if key != "" {
		for i := 0; i < len(jobs); i++ {
			if jobs[i].Key == key {
				panic("window already requested")
			}
		}
	}
	target := address(fulfiller)
	if !target.IsValid() {
		panic("invalid fulfiller address")
	}
	if deadlineBlocks < 1 || deadlineBlocks > 100000 {
		panic("invalid deadline")
	}
	lastID++
	deadline := runtime.ChainHeight() + int64(deadlineBlocks)
	jobs = append(jobs, Job{
		ID:        lastID,
		State:     "pending",
		Key:       key,
		Requester: requester,
		Fulfiller: target,
		Deadline:  deadline,
		Decision:  schedule.New("job-"+strconv.Itoa(lastID), runtime.ChainHeight()),
	})
	return lastID
}

// Fulfill records a report. Only the named fulfiller may call it, and the realm,
// not the caller, decides the outcome.
func Fulfill(cur realm, id int, observed int, answer string) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if caller != job.Fulfiller {
		panic("unauthorized fulfiller")
	}
	if job.State != "pending" {
		panic("request is not pending")
	}
	if runtime.ChainHeight() > job.Deadline {
		panic("deadline passed")
	}
	if observed < 0 || observed > 1000000 {
		panic("invalid observation")
	}
	if len(answer) > 512 {
		panic("answer too long")
	}
	jobs[index].Observed = observed
	jobs[index].Answer = answer
	jobs[index].Decision = jobs[index].Decision.Fire(runtime.ChainHeight())
	if observed <= limit {
		jobs[index].State = "accepted"
		accepted++
	} else {
		jobs[index].State = "rejected"
	}
}

func renderJob(job Job) string {
	return "id=" + strconv.Itoa(job.ID) +
		"\nstate=" + job.State +
		"\nkey=" + job.Key +
		"\nrequester=" + job.Requester.String() +
		"\nfulfiller=" + job.Fulfiller.String() +
		"\ndeadline_height=" + strconv.FormatInt(job.Deadline, 10) +
		"\nclause=" + clause +
		"\nobserved=" + strconv.Itoa(job.Observed) +
		"\nanswer=" + job.Answer +
		"\naccepted=" + strconv.Itoa(accepted) +
		"\nrequests=" + strconv.Itoa(lastID)
}

// Render is the gnoweb view: the latest job as key=value, or one job by id.
func Render(path string) string {
	if path == "" {
		if lastID == 0 {
			return "id=0\nstate=\nclause=" + clause + "\naccepted=0\nrequests=0"
		}
		return renderJob(jobs[lastID-1])
	}
	id, err := strconv.Atoi(strings.TrimSpace(path))
	if err != nil || id < 1 || id > lastID {
		return "not found"
	}
	return renderJob(jobs[id-1])
}

// Waited answers how many windows of `window` heights the job sat open before it was decided, in the
// schedule package's sentence: a report that cannot say how long it took cannot be priced.
func Waited(cur realm, id int, window int) string {
	index := indexOf(id)
	if window < 1 {
		panic("a window must be a positive number of heights")
	}
	return jobs[index].Decision.MissedMessage(runtime.ChainHeight(), int64(window))
}

// BindPayload ties an accepted answer to the digest its reporter read. Only the named fulfiller may
// bind, and only after a decision: a digest that arrives before the answer is a guess about it.
func BindPayload(cur realm, id int, digest string) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if caller != job.Fulfiller {
		panic("unauthorized fulfiller")
	}
	if job.State == "pending" {
		panic("there is no decision to bind a payload to")
	}
	jobs[index].Payload = evidence.Bind("job-"+strconv.Itoa(id)+" answer", digest, 1, true)
}

// PayloadState is "bound" or "unbound": the read a stranger uses before trusting the answer.
func PayloadState(cur realm, id int) string {
	index := indexOf(id)
	return jobs[index].Payload.State()
}

// CheckPayload refuses when the digest presented now is not the one that was bound.
func CheckPayload(cur realm, id int, digest string) string {
	index := indexOf(id)
	jobs[index].Payload.Check(digest)
	return "bound"
}

// Status is the crossing read another realm uses to observe a job.
func Status(cur realm, id int) string {
	index := indexOf(id)
	return jobs[index].State + " " + strconv.Itoa(jobs[index].Observed)
}
