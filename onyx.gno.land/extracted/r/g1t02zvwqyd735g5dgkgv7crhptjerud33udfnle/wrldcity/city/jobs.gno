package city

// Jobs: epochs, pay rates, caps and the checks made before paying a run.
//
// The realm cannot see how anyone drove. It checks that a claimed run is
// plausible: right wallet, right car, assigned destination, enough time for
// the distance, no overlapping runs, and a cap per epoch.
//
// Late runs: a run belongs to the epoch it STARTED in. If that epoch has just
// ended, the run is still accepted for a short time, using the old epoch's
// destination, cap, run counter and pay rate. It never changes the old
// epoch's worker count, which has already set the new rate.

import (
	"strconv"
	"strings"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/jobmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/cars"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/credits"
)

// jobDef holds the fixed rules of a job. Pay and cap are tunable and live in
// params ("<job>.base", "<job>.cap", ...).
type jobDef struct {
	id         string
	licence    string   // licence id required, "" for none
	bodies     []string // car body types allowed
	premium    bool     // needs a car with premium seating
	minSeconds int64
	distances  []int64 // metres to each destination; its length is the count
}

// jobState is the only per-job storage: counts for two epochs, never a list.
type jobState struct {
	epoch       int64 // the epoch the other fields describe
	workers     int64 // unique wallets paid for this job this epoch
	prevWorkers int64 // the same, for the epoch before
	rate        int64 // pay per run, frozen for the whole epoch
	prevRate    int64 // the same, for the epoch before (pays late runs)
}

// jobRuns counts one player's paid runs of one job, by the epoch each run
// started in. Only the latest two epochs are kept, so it never grows.
type jobRuns struct {
	job      string
	epoch    int64
	runs     int64 // runs started in epoch
	prevRuns int64 // runs started in epoch-1
}

// rolled returns r as it stands in epoch e.
func (r jobRuns) rolled(e int64) jobRuns {
	switch r.epoch {
	case e:
		return r
	case e - 1:
		return jobRuns{job: r.job, epoch: e, prevRuns: r.runs}
	}
	return jobRuns{job: r.job, epoch: e}
}

// runTimes is what the overlap check needs to know about a player's paid runs
// (all jobs together). Runs of one epoch are paid in time order, so three
// times are enough to place a new run before, between or after the others.
type runTimes struct {
	epoch      int64
	firstStart int64 // start of the first run started in epoch, 0 if none
	lastEnd    int64 // end of the latest run of all
	prevEnd    int64 // end of the latest run started before epoch
}

// rolled returns rt as it stands in epoch e.
func (rt runTimes) rolled(e int64) runTimes {
	if rt.epoch == e {
		return rt
	}
	return runTimes{epoch: e, lastEnd: rt.lastEnd, prevEnd: rt.lastEnd}
}

var (
	jobDefs = []*jobDef{
		{
			id:         cfg.JobBread,
			bodies:     []string{cars.BodyVan, cars.BodyHatch},
			minSeconds: cfg.BreadMinSeconds,
			distances:  cfg.BreadDistances(),
		},
		{
			id:         cfg.JobTaxi,
			licence:    cfg.LicenceTaxi,
			bodies:     []string{cars.BodyHatch, cars.BodyMuscle},
			minSeconds: cfg.TaxiMinSeconds,
			distances:  cfg.TaxiDistances(),
		},
	}
	jobStates avl.Tree // job id -> *jobState
)

// ---------------------------------------------------------------------------
// Writes (player-signed)

// CompleteJob claims the pay for one finished run and returns the credits paid.
//
//	job        job id, e.g. "bread"
//	carId      the car used; the caller must own it
//	run        the caller's run counter for this job and start epoch: 0, 1, 2, ...
//	dest       destination index, as derived by jobmath.Destination
//	startTime  when the run started (Unix seconds, chain time)
//	endTime    when it ended
//	distance   metres driven
//
// The pay is the job's rate for the epoch the run started in, whatever car was
// used. That epoch must be the current one, or the previous one if at most
// 15 minutes (LateRunWindow) have passed since startTime.
func CompleteJob(cur realm, job, carId string, run, dest, startTime, endTime, distance int64) int64 {
	caller := requireUser(cur)
	p := getPlayer(caller)
	if p == nil {
		panic("ERR_NOT_REGISTERED: register in the city first")
	}
	def := mustJob(job)
	t := now()
	epoch := jobmath.EpochOf(t)

	checkCar(def, caller, carId)
	if def.licence != "" && !contains(p.licences, def.licence) {
		panic("ERR_NO_LICENCE: this job needs the " + def.licence + " licence")
	}
	times := p.times.rolled(epoch)
	late := checkTime(def, times, t, startTime, endTime)

	// From here on, everything about the run uses its start epoch.
	rec := p.runsOf(job).rolled(epoch)
	runEpoch, done := epoch, rec.runs
	if late {
		runEpoch, done = epoch-1, rec.prevRuns
	}
	if done >= param(job+".cap") {
		panic("ERR_CAP: no " + job + " runs left in that epoch")
	}
	if run != done {
		panic("ERR_RUN: expected run " + strconv.FormatInt(done, 10))
	}
	want := jobmath.Destination(caller.String(), job, runEpoch, run, int64(len(def.distances)))
	if dest != want {
		panic("ERR_DEST: assigned destination is " + strconv.FormatInt(want, 10))
	}
	checkDistance(def, dest, endTime-startTime, distance)

	// Everything is valid: record the run, then pay.
	st := settle(job, epoch)
	pay := st.rate
	if late {
		pay = st.prevRate
		rec.prevRuns++
		times.prevEnd = endTime
		if endTime > times.lastEnd {
			times.lastEnd = endTime
		}
	} else {
		if done == 0 {
			st.workers++
		}
		rec.runs++
		if times.firstStart == 0 {
			times.firstStart = startTime
		}
		times.lastEnd = endTime
	}
	p.saveRuns(rec)
	p.times = times
	credits.Mint(cross(cur), caller, pay)
	logEvent(p.name + " finished a " + job + " run for " + strconv.FormatInt(pay, 10) + " credits")
	return pay
}

// ---------------------------------------------------------------------------
// Reads (anyone)

// Destination returns the destination index assigned to addr for one run. It
// is the same pure function CompleteJob uses, so a client can check its port.
func Destination(addr address, job string, epoch, run int64) int64 {
	return jobmath.Destination(addr.String(), job, epoch, run, int64(len(mustJob(job).distances)))
}

// JobBoard returns the current epoch's rate and rules for every job, as JSON.
func JobBoard() string {
	t := now()
	epoch := jobmath.EpochOf(t)
	parts := []string{}
	for _, def := range jobDefs {
		st := viewJob(def.id, epoch)
		parts = append(parts, "{"+
			jstr("id", def.id)+","+
			jint("rate", st.rate)+","+
			jint("rateLastEpoch", st.prevRate)+","+
			jint("cap", param(def.id+".cap"))+","+
			jint("workersThisEpoch", st.workers)+","+
			jint("workersLastEpoch", st.prevWorkers)+","+
			jstr("licence", def.licence)+","+
			`"bodies":["`+strings.Join(def.bodies, `","`)+`"],`+
			jbool("premium", def.premium)+","+
			jint("minSeconds", def.minSeconds)+","+
			jint("destinations", int64(len(def.distances)))+","+
			`"distances":[`+joinInts(def.distances)+"]}")
	}
	return "{" +
		jint("epoch", epoch) + "," +
		jint("epochEndsAt", jobmath.EpochEnd(epoch)) + "," +
		jint("now", t) + "," +
		`"jobs":[` + strings.Join(parts, ",") + "]}"
}

// ---------------------------------------------------------------------------
// Checks

func checkCar(def *jobDef, caller address, carId string) {
	owner, body, premium, _, _, _ := cars.Info(carId) // ERR_NOT_FOUND if unknown
	if owner != caller {
		panic("ERR_NOT_OWNER: you do not own car " + carId)
	}
	if !contains(def.bodies, body) {
		panic("ERR_BODY_TYPE: a " + body + " cannot do " + def.id + " runs")
	}
	if def.premium && !premium {
		panic("ERR_PREMIUM: this job needs premium seating")
	}
}

// checkTime rejects runs whose times are impossible and reports whether the
// run is late (it started in the previous epoch). The start epoch is checked
// first, which also bounds startTime before any arithmetic on it.
func checkTime(def *jobDef, times runTimes, t, start, end int64) (late bool) {
	epoch := jobmath.EpochOf(t)
	switch jobmath.EpochOf(start) {
	case epoch:
	case epoch - 1:
		late = true
		if t-start > cfg.LateRunWindow {
			panic("ERR_TIME: the epoch has ended and the run started too long ago")
		}
	default:
		panic("ERR_TIME: the run did not start in this epoch or the previous one")
	}
	if end > t {
		panic("ERR_TIME: endTime is in the future (chain time is " + strconv.FormatInt(t, 10) + ")")
	}
	if end <= start {
		panic("ERR_TIME: endTime must be after startTime")
	}
	if t-end > cfg.MaxSubmitDelay {
		panic("ERR_TIME: submitted too long after the run ended")
	}
	if end-start < def.minSeconds {
		panic("ERR_TIME: the run was too short")
	}

	// No overlaps with any paid run. A late run goes after the older runs and
	// before the new epoch's runs, which may have been submitted first.
	// Both limits start at the registration time, so this also rejects runs
	// that began before the player registered.
	overlap := start < times.lastEnd
	if late {
		overlap = start < times.prevEnd || (times.firstStart != 0 && end > times.firstStart)
	}
	if overlap {
		panic("ERR_TIME: the run overlaps another of your runs")
	}
	return late
}

func checkDistance(def *jobDef, dest, seconds, distance int64) {
	if distance < def.distances[dest] {
		panic("ERR_DISTANCE: destination is at least " + strconv.FormatInt(def.distances[dest], 10) + " m away")
	}
	if distance > seconds*cfg.MaxSpeedMps {
		panic("ERR_DISTANCE: too far for the time taken")
	}
}

// ---------------------------------------------------------------------------
// Epoch settlement (lazy: nothing runs on a timer)

// rollJob returns st as it stands in epoch e, without changing storage. Each
// epoch's rate comes from the unique workers of the epoch before it; an epoch
// that nobody worked counts as 0 workers.
func rollJob(id string, st jobState, e int64) jobState {
	switch st.epoch {
	case e:
		return st
	case e - 1:
		return jobState{epoch: e, prevWorkers: st.workers, prevRate: st.rate, rate: currentRate(id, st.workers)}
	}
	// Epoch e-1 was never settled, so nobody worked in it. Its own rate (for
	// late runs) depends on epoch e-2, which st may still describe.
	before := int64(0)
	if st.epoch == e-2 {
		before = st.workers
	}
	return jobState{epoch: e, prevRate: currentRate(id, before), rate: currentRate(id, 0)}
}

// viewJob is the read-only version of settle.
func viewJob(id string, e int64) jobState {
	return rollJob(id, *mustState(id), e)
}

// settle stores the state of job id for epoch e, freezing its rate on the
// first write after a boundary, and returns the stored state.
func settle(id string, e int64) *jobState {
	st := mustState(id)
	if st.epoch != e {
		*st = rollJob(id, *st, e)
	}
	return st
}

func currentRate(id string, workers int64) int64 {
	return jobmath.Rate(param(id+".base"), param(id+".typical"), workers, param(id+".floor"), param(id+".ceiling"))
}

// ---------------------------------------------------------------------------
// Helpers

// runsOf returns a copy of the player's record for a job (empty if none).
func (p *player) runsOf(job string) jobRuns {
	for _, r := range p.jobs {
		if r.job == job {
			return r
		}
	}
	return jobRuns{job: job}
}

// saveRuns stores the player's record for its job.
func (p *player) saveRuns(rec jobRuns) {
	for i := range p.jobs {
		if p.jobs[i].job == rec.job {
			p.jobs[i] = rec
			return
		}
	}
	p.jobs = append(p.jobs, rec)
}

// playerJobsJSON returns the player's counters for every job this epoch.
// destination is the next run's destination, or -1 when the cap is reached.
func playerJobsJSON(addr address, p *player, epoch int64) string {
	parts := []string{}
	for _, def := range jobDefs {
		rec := p.runsOf(def.id).rolled(epoch)
		runs := rec.runs
		limit := param(def.id + ".cap")
		dest := int64(-1)
		if runs < limit {
			dest = Destination(addr, def.id, epoch, runs)
		}
		parts = append(parts, strconv.Quote(def.id)+":{"+
			jint("runs", runs)+","+
			jint("cap", limit)+","+
			jint("nextRun", runs)+","+
			jint("rate", viewJob(def.id, epoch).rate)+","+
			jint("destination", dest)+","+
			jint("runsLastEpoch", rec.prevRuns)+"}")
	}
	return "{" + strings.Join(parts, ",") + "}"
}

func findJob(id string) *jobDef {
	for _, def := range jobDefs {
		if def.id == id {
			return def
		}
	}
	return nil
}

func mustJob(id string) *jobDef {
	def := findJob(id)
	if def == nil {
		panic("ERR_BAD_JOB: unknown job")
	}
	return def
}

func mustState(id string) *jobState {
	v := jobStates.Get(id)
	if v == nil {
		panic("ERR_BAD_JOB: unknown job")
	}
	return v.(*jobState)
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func joinInts(list []int64) string {
	parts := []string{}
	for _, n := range list {
		parts = append(parts, strconv.FormatInt(n, 10))
	}
	return strings.Join(parts, ",")
}
