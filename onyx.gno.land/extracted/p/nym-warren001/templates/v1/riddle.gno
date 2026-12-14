package templates

import "gno.land/p/nym-warren001/kit/v1"

// Riddle is a question written on something. "read <noun>" or "examine
// <noun>" shows the Question; "answer <words>" checks the words against
// Answers. Both sides are compared as plain words, ignoring case,
// punctuation and the articles a/an/the, so "answer: A shadow!" matches
// "shadow" and "It's an echo" matches "its echo".
//
// The first right answer grants Reward and, if Solves is set, marks the room
// solved for the player. The flag FlagKey() ("riddle-<Noun>", value
// "solved") makes sure both happen once per player.
//
// "answer" names no object, so a room should hold one Riddle. Prop is the
// scene prop the riddle is written on; players may call it by that name too.
type Riddle struct {
	Prop     string    // scene prop, e.g. "book"
	Noun     string    // what players read; default Prop, else "riddle"
	Question string    // default "The words on the <noun> have worn away."
	Answers  []string  // accepted answers; at least one
	Reward   kit.Grant // item for the first right answer; zero for none
	Right    string    // default "That's it! The riddle is solved."
	Wrong    string    // default "That is not the answer."
	Solves   bool      // a right answer solves the room
}

// Handle handles "read"/"examine" naming the riddle, and "answer".
func (q Riddle) Handle(ctx kit.Ctx) (kit.Reply, bool) {
	switch ctx.Verb {
	case "read", "examine":
		if !refers(ctx.Args, q.Prop, q.noun()) {
			return kit.Reply{}, false
		}
		q.check()
		r := kit.Say(orElse(q.Question, "The words on the "+q.noun()+" have worn away."))
		if q.Solved(ctx) {
			r = r.Then("You have already solved it.")
		}
		return r, true
	case "answer":
		q.check()
		return q.answer(ctx), true
	}
	return kit.Reply{}, false
}

// Solved reports whether the player in ctx has answered the riddle.
func (q Riddle) Solved(ctx kit.Ctx) bool { return ctx.HasFlag(q.FlagKey()) }

// FlagKey is the per-player flag recording the answer.
func (q Riddle) FlagKey() string { return flagKey("riddle-", q.noun()) }

func (q Riddle) answer(ctx kit.Ctx) kit.Reply {
	key := q.FlagKey()
	if ctx.HasFlag(key) {
		return kit.Say("You have already solved the riddle.")
	}
	guess := phrase(ctx.Args)
	if len(guess) == 0 {
		return kit.Say("Answer what? Try: answer <words>.")
	}
	if !q.accepts(guess) {
		return kit.Say(orElse(q.Wrong, "That is not the answer."))
	}
	r := kit.Say(orElse(q.Right, "That's it! The riddle is solved.")).Set(key, "solved")
	if prize, ok := reward(q.Reward, "Riddle", q.noun()); ok {
		r = give(r, prize, "You receive the "+prize.Name+".")
	}
	if q.Solves {
		r = r.Solve()
	}
	return r
}

// accepts reports whether guess, as words, is one of the answers.
func (q Riddle) accepts(guess []string) bool {
	for _, a := range q.Answers {
		want := words(a)
		if len(want) == 0 {
			fail("Riddle", q.noun(), "answer "+quote(a)+" has no words")
		}
		if same(want, guess) {
			return true
		}
	}
	return false
}

func (q Riddle) noun() string { return orElse(q.Noun, orElse(q.Prop, "riddle")) }

func (q Riddle) check() {
	if len(q.Answers) == 0 {
		fail("Riddle", q.noun(), "no Answers")
	}
	checkGrant(q.Reward, "Riddle", q.noun())
}
