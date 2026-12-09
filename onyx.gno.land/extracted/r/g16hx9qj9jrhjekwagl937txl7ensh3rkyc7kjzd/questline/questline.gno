// Package questline records each builder's progress through the Community
// Poll project. Only this realm marks a quest complete; the web app and the AI
// guide just read what it says.
//
//   - Quest 1 (Understand): CompleteExplore checks the Town Square poll
//     recorded a vote from the caller.
//   - Quest 2 (Build): Register is called by the learner's own deployed
//     realm. Only the owner of gno.land/r/<address>/ can deploy there, so a
//     call from that realm proves this address deployed an app.
//   - Quest 3 (Verify): VerifyPoll calls the learner's live functions and
//     checks how they behave.
package questline

import (
	"errors"
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/pollref"
	"gno.land/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/voterb"
)

// selfURL is this realm's page on gnoweb. The deploy script rewrites the
// placeholder namespace, like every other gno.land/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/ path.
const selfURL = "/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/questline"

type record struct {
	explored   bool
	realm      string // pkgpath of the learner's registered app
	verified   bool
	verifiedAt int64  // block height of the first passing check
	lastResult string // short summary of the latest check
	checks     int    // number of verification attempts
}

var (
	records  avl.Tree // address string -> *record
	builders []string // addresses in registration order, for the home page
	verified int
)

func get(addr address) *record {
	if v := records.Get(addr.String()); v != nil {
		return v.(*record)
	}
	r := &record{}
	records.Set(addr.String(), r)
	return r
}

// ---------- Quest 1 ----------

// CompleteExplore marks Quest 1 done for the calling user, once the Town Square
// poll shows they voted.
func CompleteExplore(cur realm) error {
	caller := cur.Previous()
	if !caller.IsUser() {
		return errors.New("call this from your own key, not from a realm")
	}
	if !pollref.HasVoted(caller.Address()) {
		return errors.New("the Town Square poll has no vote from you yet")
	}
	get(caller.Address()).explored = true
	return nil
}

// ---------- Quest 2 ----------

// ownerOf returns the address in a pkgpath of the form
// gno.land/r/<address>/<name>.
func ownerOf(pkgpath string) (address, error) {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(pkgpath, prefix) {
		return "", errors.New("not a realm path: " + pkgpath)
	}
	parts := strings.Split(pkgpath[len(prefix):], "/")
	if len(parts) < 2 {
		return "", errors.New("your app must live at gno.land/r/<your address>/<name>")
	}
	owner := address(parts[0])
	if !owner.IsValid() {
		return "", errors.New("your app must live at gno.land/r/<your address>/<name>")
	}
	return owner, nil
}

// Register links the calling realm to its owner's progress record. It must be
// called by the learner's deployed app (see Register in the starter code).
func Register(cur realm) error {
	caller := cur.Previous()
	if !caller.IsCode() {
		return errors.New("Register must be called by your deployed app, not directly")
	}
	owner, err := ownerOf(caller.PkgPath())
	if err != nil {
		return err
	}
	r := get(owner)
	if !r.explored {
		return errors.New("finish Quest 1 first: vote in the Town Square poll")
	}
	if r.realm == "" {
		builders = append(builders, owner.String())
	}
	if r.realm != caller.PkgPath() {
		// A new app replaces the old one, so it must pass Quest 3 again.
		r.realm = caller.PkgPath()
		if r.verified {
			r.verified = false
			verified--
		}
		r.verifiedAt = 0
		r.lastResult = ""
	}
	return nil
}

// ---------- Quest 3 ----------

type CreateFn = func(realm, string, []string) (int, error)
type VoteFn = func(realm, int, int) error
type TallyFn = func(int) ([]int, error)

// VerifyPoll checks the calling app's poll functions and records the result.
// It returns a step-by-step report. Every step is a real call to the app.
func VerifyPoll(cur realm, create CreateFn, vote VoteFn, tally TallyFn) string {
	caller := cur.Previous()
	if !caller.IsCode() {
		return "FAIL: VerifyPoll must be called by your app's Prove function"
	}
	owner, err := ownerOf(caller.PkgPath())
	if err != nil {
		return "FAIL: " + err.Error()
	}
	r := get(owner)
	if r.realm != caller.PkgPath() {
		return "FAIL: register this app first (Quest 2)"
	}
	r.checks++

	var log strings.Builder
	pass := func(msg string) { log.WriteString("ok   " + msg + "\n") }
	fail := func(msg string) string {
		log.WriteString("FAIL " + msg + "\n")
		r.lastResult = "failed: " + msg
		return "FAIL\n" + log.String()
	}

	// 1. Create a poll.
	id, err := create(cross(cur), "Questline check", []string{"yes", "no"})
	if err != nil {
		return fail("CreatePoll returned an error: " + err.Error())
	}
	pass("CreatePoll made poll " + strconv.Itoa(id))

	// 2. An option that doesn't exist must be refused. (Checked before this
	// address votes, so "already voted" can't be the reason it's refused.)
	if err := vote(cross(cur), id, 7); err == nil {
		return fail("a vote for option 7 (which doesn't exist) was accepted")
	}
	pass("vote for a missing option refused")

	// 3. First vote from the verifier.
	if err := vote(cross(cur), id, 0); err != nil {
		return fail("a first vote was rejected: " + err.Error())
	}
	pass("first vote accepted")

	// 4. The same voter again must be refused.
	if err := vote(cross(cur), id, 1); err == nil {
		return fail("the same address voted twice")
	}
	pass("second vote from the same address refused")

	// 5. A different voter must still be allowed.
	if err := voterb.CastVote(cross(cur), vote, id, 1); err != nil {
		return fail("a different address could not vote: " + err.Error())
	}
	pass("a different address could vote")

	// 6. The tally must count exactly one vote each.
	counts, err := tally(id)
	if err != nil {
		return fail("Tally returned an error: " + err.Error())
	}
	if len(counts) != 2 || counts[0] != 1 || counts[1] != 1 {
		return fail("Tally should be [1 1], got " + fmtInts(counts))
	}
	pass("Tally is [1 1]")

	if !r.verified {
		r.verified = true
		r.verifiedAt = runtime.ChainHeight()
		verified++
	}
	r.lastResult = "passed"
	return "PASS\n" + log.String()
}

func fmtInts(xs []int) string {
	s := make([]string, len(xs))
	for i, x := range xs {
		s[i] = strconv.Itoa(x)
	}
	return "[" + strings.Join(s, " ") + "]"
}

// ---------- Reading progress ----------

// Progress returns addr's progress as a JSON object, for the web app.
func Progress(addr address) string {
	v := records.Get(addr.String())
	if v == nil {
		return `{"explored":false,"realm":"","verified":false,"verifiedAt":0,"lastResult":"","checks":0}`
	}
	r := v.(*record)
	return `{"explored":` + strconv.FormatBool(r.explored) +
		`,"realm":` + strconv.Quote(r.realm) +
		`,"verified":` + strconv.FormatBool(r.verified) +
		`,"verifiedAt":` + strconv.FormatInt(r.verifiedAt, 10) +
		`,"lastResult":` + strconv.Quote(r.lastResult) +
		`,"checks":` + strconv.Itoa(r.checks) + `}`
}

// Render shows the home page, or one builder's page at path "u/<address>".
// The path is user input: only a valid address is ever echoed back.
func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		addr := address(path[2:])
		if !addr.IsValid() {
			return "# Not found\n\nThat isn't a valid address."
		}
		v := records.Get(addr.String())
		if v == nil {
			return "# " + addr.String() + "\n\nNo Questline progress yet."
		}
		r := v.(*record)
		var b strings.Builder
		b.WriteString("# Builder " + addr.String() + "\n\n")
		b.WriteString("- Quest 1, Understand: " + done(r.explored) + "\n")
		b.WriteString("- Quest 2, Build: " + done(r.realm != ""))
		if r.realm != "" {
			b.WriteString(" ([" + r.realm + "](/" + strings.TrimPrefix(r.realm, "gno.land/") + "))")
		}
		b.WriteString("\n- Quest 3, Verify: " + done(r.verified))
		if r.verified {
			b.WriteString(" at block " + strconv.FormatInt(r.verifiedAt, 10))
		}
		b.WriteString("\n")
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# Questline: Community Poll\n\n")
	b.WriteString("Build a real poll app on Gno.land, one quest at a time. This realm records progress; only it can mark a quest complete.\n\n")
	b.WriteString("Builders who deployed an app: " + strconv.Itoa(len(builders)) + ". Apps that passed the chain's check: " + strconv.Itoa(verified) + ".\n\n")
	if len(builders) > 0 {
		b.WriteString("## Latest builders\n\n")
		for i := len(builders) - 1; i >= 0 && i >= len(builders)-10; i-- {
			b.WriteString("- [" + builders[i] + "](" + selfURL + ":u/" + builders[i] + ")\n")
		}
	}
	return b.String()
}

func done(ok bool) string {
	if ok {
		return "done"
	}
	return "not yet"
}
