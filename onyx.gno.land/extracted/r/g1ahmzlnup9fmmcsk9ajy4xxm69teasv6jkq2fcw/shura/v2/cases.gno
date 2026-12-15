package shura

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxReason   = 280
	maxExcerpt  = 280
	maxLink     = 200
	maxItem     = 64
	maxOpenEach = 3 // open cases one reporter may have started in one room
	maxReplies  = 3 // author replies per case
)

var (
	cases    avl.Tree // padded ID -> *Case
	caseSeq  int
	allOrder []int // every case ID, oldest first
)

// Report is for people: report content in any app to a room.
// app is the app's realm path and item its ID for the content.
func Report(cur realm, room, app, item, link string, rule int, reason string) int {
	caller := cur.Previous().Address()
	if !cur.Previous().IsUser() {
		panic("apps should call Flag, which records the app's path")
	}
	r := mustRoom(room)
	return r.open(clip(app, maxLink), item, "", "", link, caller, rule, reason, nil)
}

// Flag is for apps: an app realm reports one of its items on behalf of a user.
// The app's path is taken from the calling realm, so it cannot be faked.
//
//	shura.Flag(cross(cur), "tavern", id, post.Author, post.Text, link, caller, rule, reason)
func Flag(cur realm, room, item string, author address, excerpt, link string, reporter address, rule int, reason string) int {
	prev := cur.Previous()
	if prev.IsUser() {
		panic("Flag is for apps; people use Report")
	}
	r := mustRoom(room)
	return r.open(prev.PkgPath(), item, author, excerpt, link, reporter, rule, reason, nil)
}

// Vote decides a case. Choices are "hide" or "keep" while a case is open, and
// "restore" or "uphold" while it is under appeal. note is public and optional.
func Vote(cur realm, room string, caseID int, choice, note string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	c := mustCaseIn(r, caseID)
	note = clip(note, maxReason)

	switch c.Status {
	case StatusOpen:
		if choice != "hide" && choice != "keep" {
			panic("choose hide or keep")
		}
		r.assertCanJudge(c, caller, false)
		if votedIn(c.First, caller) {
			panic("you already voted on this case")
		}
		c.First = append(c.First, Ballot{Who: caller, Choice: choice, Note: note, At: height()})
		if m := r.member(caller); m != nil {
			m.Votes++
			if choice == "hide" {
				m.Hides++
			}
		}
		c.log(caller, "Voted to "+choice+withNote(note))
		chain.Emit("Voted", "room", r.Name, "case", c.idString(), "choice", choice, "voter", caller.String())
		r.decide(c)

	case StatusAppealed:
		if choice != "restore" && choice != "uphold" {
			panic("this case is under appeal: choose restore or uphold")
		}
		r.assertCanJudge(c, caller, true)
		if votedIn(c.Second, caller) {
			panic("you already voted on this appeal")
		}
		c.Second = append(c.Second, Ballot{Who: caller, Choice: choice, Note: note, At: height()})
		if m := r.member(caller); m != nil {
			m.Votes++
		}
		c.log(caller, "Voted to "+choice+withNote(note))
		chain.Emit("Voted", "room", r.Name, "case", c.idString(), "choice", choice, "voter", caller.String())
		r.decideAppeal(c)

	default:
		panic("this case is closed: " + c.Status.String())
	}
}

// Reply lets the author answer a report while the case is open or appealed.
func Reply(cur realm, room string, caseID int, text string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	c := mustCaseIn(r, caseID)
	if c.Author == "" || caller != c.Author {
		panic("only the author of the content can reply")
	}
	if c.Status != StatusOpen && c.Status != StatusAppealed {
		panic("this case is closed")
	}
	text = clip(text, maxReason)
	if text == "" {
		panic("write a reply")
	}
	n := 0
	for _, e := range c.Timeline {
		if e.Who == caller && len(e.What) > 8 && e.What[:8] == "Replied:" {
			n++
		}
	}
	if n >= maxReplies {
		panic("an author can reply 3 times per case")
	}
	c.log(caller, "Replied: "+text)
	chain.Emit("AuthorReplied", "room", r.Name, "case", c.idString())
}

// Appeal asks the room to look again at hidden content. Only the author can
// appeal (anyone, if the app did not name an author). Members who voted the
// first time cannot vote on the appeal.
func Appeal(cur realm, room string, caseID int, reason string) {
	caller := cur.Previous().Address()
	r := mustRoom(room)
	c := mustCaseIn(r, caseID)
	if c.Status != StatusHidden {
		panic("only hidden content can be appealed, once")
	}
	if c.Board {
		panic("boards2 cannot un-hide threads yet, so this case cannot be appealed")
	}
	if c.Author != "" && caller != c.Author {
		panic("only the author can appeal")
	}
	reason = clip(reason, maxReason)
	if reason == "" {
		panic("say why the decision was wrong")
	}
	c.Status = StatusAppealed
	c.AppealBy = caller
	c.AppealWhy = reason
	c.log(caller, "Appealed: "+reason)
	chain.Emit("Appealed", "room", r.Name, "case", c.idString(), "by", caller.String())
}

// --- internals ---

func (r *Room) open(app, item string, author address, excerpt, link string, reporter address, rule int, reason string, action func()) int {
	reason = clip(reason, maxReason)
	if rule < 0 || rule > len(r.Rules) {
		panic("this room has no rule " + strconv.Itoa(rule))
	}
	if reason == "" {
		panic("a reason is required")
	}
	item = clip(item, maxItem)
	if item == "" {
		panic("missing item")
	}
	key := app + "|" + item

	if v := r.latest.Get(key); v != nil {
		c := mustCase(v.(int))
		if c.Status != StatusOpen {
			panic("this content was already reviewed: case #" + c.idString() + " (" + c.Status.String() + ")")
		}
		if c.isReporter(reporter) {
			panic("you already reported this: case #" + c.idString())
		}
		c.Reporters = append(c.Reporters, reporter)
		c.log(reporter, "Also reported: "+reason)
		chain.Emit("Reported", "room", r.Name, "case", c.idString(), "reporter", reporter.String())
		return c.ID
	}

	if openCount(r, reporter) >= maxOpenEach {
		panic("you have 3 open reports in this room; wait for a decision")
	}

	caseSeq++
	c := &Case{
		ID:        caseSeq,
		Room:      r.Name,
		App:       app,
		Item:      item,
		Link:      clip(link, maxLink),
		Excerpt:   clip(excerpt, maxExcerpt),
		Author:    author,
		Reporters: []address{reporter},
		Rule:      rule,
		Reason:    reason,
		Status:    StatusOpen,
		Opened:    height(),
		action:    action,
		Board:     action != nil,
	}
	c.log(reporter, "Reported: "+citeRule(r, rule)+reason)
	cases.Set(padID(c.ID), c)
	allOrder = append(allOrder, c.ID)
	r.cases = append(r.cases, c.ID)
	r.latest.Set(key, c.ID)
	r.openBy.Set(reporter.String(), openCount(r, reporter)+1)
	chain.Emit("CaseOpened", "room", r.Name, "case", c.idString(), "app", app, "item", item)
	return c.ID
}

// assertCanJudge applies who may vote. Solo rooms: the owner only. Otherwise:
// members who are neither the author nor a reporter, and, for an appeal,
// who did not vote the first time.
func (r *Room) assertCanJudge(c *Case, a address, appeal bool) {
	if r.Mode == Solo {
		if a != r.Owner {
			panic("this room is Solo: only the owner decides")
		}
		return
	}
	if !r.isMember(a) {
		panic("only members of " + r.Name + " can vote")
	}
	if !r.canVote(a) {
		panic("you need " + strconv.Itoa(r.Vouches) + " vouch(es) from members of " + r.Name + " before you can vote")
	}
	if c.Author != "" && a == c.Author {
		panic("you cannot judge your own content")
	}
	if c.isReporter(a) {
		panic("you reported this, so you cannot judge it")
	}
	if appeal && votedIn(c.First, a) {
		panic("you voted the first time, so a fresh panel judges the appeal")
	}
}

// canJudge is assertCanJudge without panicking, for queues and the web app.
func (r *Room) canJudge(c *Case, a address) bool {
	appeal := c.Status == StatusAppealed
	if c.Status != StatusOpen && !appeal {
		return false
	}
	if appeal && votedIn(c.Second, a) || !appeal && votedIn(c.First, a) {
		return false
	}
	if r.Mode == Solo {
		return a == r.Owner
	}
	if !r.canVote(a) || (c.Author != "" && a == c.Author) || c.isReporter(a) {
		return false
	}
	return !appeal || !votedIn(c.First, a)
}

func citeRule(r *Room, n int) string {
	if t := r.ruleText(n); t != "" {
		return "breaks rule " + strconv.Itoa(n) + " (" + t + "): "
	}
	return ""
}

// needed is how many votes on one side decide. An appeal needs the full
// quorum too, from members who did not judge the first time: if there are
// not enough of them yet, the appeal waits for more members.
func (r *Room) needed(c *Case, appeal bool) int {
	if r.Mode == Solo {
		return 1
	}
	return r.Quorum
}

func (r *Room) eligibleForAppeal(c *Case) int {
	n := 0
	r.members.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Member)
		if !m.Pending && m.Addr != c.Author && !c.isReporter(m.Addr) && !votedIn(c.First, m.Addr) {
			n++
		}
		return false
	})
	return n
}

func (r *Room) decide(c *Case) {
	need := r.needed(c, false)
	hide, keep := count(c.First, "hide"), count(c.First, "keep")
	switch {
	case hide >= need:
		c.Status = StatusHidden
		c.log("", ufmt.Sprintf("Decided to hide: %d of %d votes", hide, need))
		r.closeOpen(c)
		c.runHeld()
	case keep >= need:
		c.Status = StatusKept
		c.action = nil
		c.log("", ufmt.Sprintf("Decided to keep: %d of %d votes", keep, need))
		r.closeOpen(c)
	default:
		return
	}
	c.Decided = height()
	chain.Emit("CaseDecided", "room", r.Name, "case", c.idString(), "status", c.Status.String())
}

func (r *Room) decideAppeal(c *Case) {
	need := r.needed(c, true)
	restore, uphold := count(c.Second, "restore"), count(c.Second, "uphold")
	switch {
	case restore >= need:
		c.Status = StatusRestored
		c.log("", ufmt.Sprintf("Appeal won, restored: %d of %d votes", restore, need))
		r.scoreHideVoters(c, true)
	case uphold >= need:
		c.Status = StatusUpheld
		c.log("", ufmt.Sprintf("Appeal lost, stays hidden: %d of %d votes", uphold, need))
		r.scoreHideVoters(c, false)
	default:
		return
	}
	c.Decided = height()
	chain.Emit("AppealDecided", "room", r.Name, "case", c.idString(), "status", c.Status.String())
}

func (r *Room) scoreHideVoters(c *Case, overturned bool) {
	for _, b := range c.First {
		if b.Choice != "hide" {
			continue
		}
		if m := r.member(b.Who); m != nil {
			if overturned {
				m.Overturned++
			} else {
				m.Upheld++
			}
		}
	}
}

func (r *Room) closeOpen(c *Case) {
	first := c.Reporters[0].String()
	n := openCount(r, c.Reporters[0]) - 1
	if n <= 0 {
		r.openBy.Remove(first)
	} else {
		r.openBy.Set(first, n)
	}
}

// runHeld applies a held boards2 action once the room decided to hide.
func (c *Case) runHeld() {
	if c.action == nil {
		return
	}
	fn := c.action
	c.action = nil
	fn()
	c.log("", "Applied on the board")
}

func (c *Case) log(who address, what string) {
	c.Timeline = append(c.Timeline, Entry{At: height(), Who: who, What: what})
}

func openCount(r *Room, a address) int {
	v := r.openBy.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

func mustCase(id int) *Case {
	v := cases.Get(padID(id))
	if v == nil {
		panic("no case #" + strconv.Itoa(id))
	}
	return v.(*Case)
}

func mustCaseIn(r *Room, id int) *Case {
	c := mustCase(id)
	if c.Room != r.Name {
		panic("case #" + strconv.Itoa(id) + " belongs to room " + c.Room)
	}
	return c
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}

func withNote(note string) string {
	if note == "" {
		return ""
	}
	return ": " + note
}
