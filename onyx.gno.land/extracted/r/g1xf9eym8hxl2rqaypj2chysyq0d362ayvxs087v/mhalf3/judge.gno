package mhalf3



// Judge records one cat's vote in the ballot that is open.
//
// picks holds the ids of the assigned projects the judge votes for, in any
// order ("4,17,9"): as many as there are seats to fill, three at most. So a
// group round takes three, each worth one point, and the final takes one: the
// champion. GetHack tells the seats.
//
// marks is the judge's notebook: a number from 0 to 63 per assigned project,
// in the order GetAssignment returns them, adding 1 if the video explains the
// problem, 2 if it shows the project working, 4 if it explains how it's made,
// 8 if the idea is new, 16 if the judge would use it and 32 if it is easy to
// follow. Authors see them; they don't change the score.
//
// notes is empty or has one line per project, which may be empty too.
// Runoffs take neither marks nor notes.
func Judge(cur realm, catID int, picks, marks, notes string) { panic("stub") }

// Advance moves a hackathon on when a stage reaches its closing time. Anyone
// can call it, so nothing depends on the organizer. It must be a direct call:
// see newRng.
func Advance(cur realm, hackID int) { panic("stub") }

// startRound begins a group round or the final in its own slot of the calendar.
// If the previous one ended early, judges can already see their projects but
// voting waits for the published hour.
func (h *hack) startRound(ids []int) { panic("stub") }

func (h *hack) slotStart() int64 { return h.buildEnds + h.delay + int64(h.round-1)*h.slot }

// startRunoff repeats the vote among tied projects only, with less and less
// time, inside the same slot.
func (h *hack) startRunoff(ids []int) { panic("stub") }

// openBallot sets the vote for its published hours. A small delay in calling
// Advance comes out of the voting time. After a bigger one, more than a quarter
// of it, people are no longer waiting: the vote keeps its full length and opens
// after as much notice, and the rest of the calendar moves with it.
func (h *hack) openBallot(ids []int, from, to int64) { panic("stub") }

// picks is how many projects a judge votes for in the open ballot: one for
// each seat, three at most, and always fewer than the judge was given.
func (h *hack) picks(assigned int) int { panic("stub") }

// assignment lists the projects a cat judges now, never its own: all of them
// when ten or fewer remain, nine drawn at random otherwise. It is empty for
// the cats whose project is in a runoff.
func (h *hack) assignment(c *cat) []int { panic("stub") }

// closeBallot counts the votes. Projects clearly above the cut go through and
// those clearly below are out. The ones tied on the line play a runoff for the
// seats left, up to three times. The final works the same, with one seat.
func (h *hack) closeBallot() { panic("stub") }

// rate turns votes into a score from 0 to 1,000,000 when each project was seen
// by different judges. It is the share of the judges who saw a project that
// voted for it, so judges who don't show up never hurt it. Two imaginary
// average judges (who vote for picks of every nine projects) keep a single
// lucky vote from beating a project many judges liked.
func rate(points, seen, picks int) int { panic("stub") }

// finish sets every prize.
func (h *hack) finish(champion int) { panic("stub") }

func ballotKey(round, seat int) string { return pad(round) + "/" + pad(seat) }

// eachNote visits the feedback about a project, reading at most scan votes from
// a key on, until fn returns true. It returns the key to go on from, or an
// empty string at the end: in a big event one query can't read every vote.
func (h *hack) eachNote(projectID int, from string, scan int, fn func(round, seat, marks int, text string) bool) string { panic("stub") }

func parseMarks(s string, want int) string { panic("stub") }

func parsePicks(s string, want int, assigned []int) []int { panic("stub") }

func contains(list []int, v int) bool { panic("stub") }

// ranking orders projects from best to worst. Only the score decides who goes
// through without a runoff. The rest settles what is still level after the
// last one: the last group round and then luck, drawn when the votes are
// counted. Submitting early gives nothing, so nobody rushes in a placeholder.
// Mix never gives two ids the same number, so the order is never in doubt.
type ranking struct {
	list []*project
	luck uint64
}

func (r ranking) Len() int      { return len(r.list) }
func (r ranking) Swap(i, j int) { r.list[i], r.list[j] = r.list[j], r.list[i] }
func (r ranking) Less(i, j int) bool { panic("stub") }

func (r ranking) ids(from, to int) []int { panic("stub") }
