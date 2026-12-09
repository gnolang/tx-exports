// Package agenda keeps an event's programme: sessions on one or more days
// and tracks (rooms), and talk proposals that the organisers accept into the
// programme or reject.
//
// It holds no permissions of its own: the realm that stores an Agenda
// decides who may call each method (Doorlist lets anyone propose and only
// hosts accept, add or remove).
//
//	var a agenda.Agenda
//	s, _ := a.AddSession("Opening", "Ada", "Main hall", "", start, 30, "")
//	p, _ := a.Propose(alice, "Realms that import realms", "Alice", 20, "...", now)
//	a.Accept(p.ID, "Room B", start.Add(time.Hour)) // becomes a session
//	md := a.Markdown(time.UTC)                    // a day-by-day programme
package agenda

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Limits keep an agenda's storage and rendering bounded.
const (
	MaxSessions  = 200
	MaxProposals = 500
	MaxTitle     = 100
	MaxName      = 60
	MaxTrack     = 40
	MaxAbstract  = 600
	MaxMinutes   = 24 * 60
)

var (
	ErrFull       = errors.New("agenda: full")
	ErrNoTitle    = errors.New("agenda: a session needs a title")
	ErrMinutes    = errors.New("agenda: length must be 1 minute to 24 hours")
	ErrAbstract   = errors.New("agenda: abstract is limited to 600 bytes")
	ErrNoSession  = errors.New("agenda: no such session")
	ErrNoProposal = errors.New("agenda: no such proposal")
	ErrDecided    = errors.New("agenda: the proposal was already decided")
)

// Status of a proposal.
type Status int

const (
	Pending Status = iota
	Accepted
	Rejected
)

func (s Status) String() string {
	switch s {
	case Pending:
		return "pending"
	case Accepted:
		return "accepted"
	case Rejected:
		return "rejected"
	}
	return "?"
}

// Session is one slot of the programme.
type Session struct {
	ID          int
	Title       string
	Speaker     string
	SpeakerAddr address // optional
	Track       string  // room or stream; "" for a single-track event
	Abstract    string
	Start       time.Time
	Minutes     int
	Proposal    int // the proposal it came from, 0 if added directly
}

// End is when the session finishes.
func (s Session) End() time.Time { return s.Start.Add(time.Duration(s.Minutes) * time.Minute) }

// Proposal is a talk someone offered.
type Proposal struct {
	ID       int
	By       address
	Title    string
	Speaker  string
	Minutes  int
	Abstract string
	At       time.Time
	Status   Status
	Note     string // the organisers' reason, for a rejection
	Session  int    // the session it became, once accepted
}

// Agenda is a programme and its proposals. The zero value is ready to use.
type Agenda struct {
	sessions  []*Session // sorted by start, then track
	proposals []*Proposal
	nextS     int
	nextP     int
}

// AddSession puts a session on the programme.
func (a *Agenda) AddSession(title, speaker, track string, speakerAddr address, start time.Time, minutes int, abstract string) (Session, error) {
	if len(a.sessions) >= MaxSessions {
		return Session{}, ErrFull
	}
	title = clean(title, MaxTitle)
	if title == "" {
		return Session{}, ErrNoTitle
	}
	if minutes < 1 || minutes > MaxMinutes {
		return Session{}, ErrMinutes
	}
	if len(abstract) > MaxAbstract {
		return Session{}, ErrAbstract
	}
	a.nextS++
	s := &Session{
		ID: a.nextS, Title: title, Speaker: clean(speaker, MaxName), SpeakerAddr: speakerAddr,
		Track: clean(track, MaxTrack), Abstract: strings.TrimSpace(abstract), Start: start, Minutes: minutes,
	}
	a.insert(s)
	return *s, nil
}

// RemoveSession takes a session off the programme.
func (a *Agenda) RemoveSession(id int) error {
	for i, s := range a.sessions {
		if s.ID == id {
			a.sessions = append(a.sessions[:i], a.sessions[i+1:]...)
			return nil
		}
	}
	return ErrNoSession
}

// Propose records a talk proposal.
func (a *Agenda) Propose(by address, title, speaker string, minutes int, abstract string, now time.Time) (Proposal, error) {
	if len(a.proposals) >= MaxProposals {
		return Proposal{}, ErrFull
	}
	title = clean(title, MaxTitle)
	if title == "" {
		return Proposal{}, ErrNoTitle
	}
	if minutes < 1 || minutes > MaxMinutes {
		return Proposal{}, ErrMinutes
	}
	if len(abstract) > MaxAbstract {
		return Proposal{}, ErrAbstract
	}
	a.nextP++
	p := &Proposal{
		ID: a.nextP, By: by, Title: title, Speaker: clean(speaker, MaxName), Minutes: minutes,
		Abstract: strings.TrimSpace(abstract), At: now,
	}
	a.proposals = append(a.proposals, p)
	return *p, nil
}

// Accept turns a pending proposal into a session at the given time and track.
func (a *Agenda) Accept(id int, track string, start time.Time) (Session, error) {
	p := a.proposal(id)
	if p == nil {
		return Session{}, ErrNoProposal
	}
	if p.Status != Pending {
		return Session{}, ErrDecided
	}
	s, err := a.AddSession(p.Title, p.Speaker, track, p.By, start, p.Minutes, p.Abstract)
	if err != nil {
		return Session{}, err
	}
	a.session(s.ID).Proposal = p.ID
	p.Status = Accepted
	p.Session = s.ID
	return *a.session(s.ID), nil
}

// Reject declines a pending proposal, with an optional note.
func (a *Agenda) Reject(id int, note string) error {
	p := a.proposal(id)
	if p == nil {
		return ErrNoProposal
	}
	if p.Status != Pending {
		return ErrDecided
	}
	p.Status = Rejected
	p.Note = clean(note, MaxTitle)
	return nil
}

// Session returns a copy of a session.
func (a *Agenda) Session(id int) (Session, bool) {
	if s := a.session(id); s != nil {
		return *s, true
	}
	return Session{}, false
}

// Sessions returns copies of every session, in programme order.
func (a *Agenda) Sessions() []Session {
	out := make([]Session, len(a.sessions))
	for i, s := range a.sessions {
		out[i] = *s
	}
	return out
}

// Proposals returns copies of the proposals with the given status, oldest first.
func (a *Agenda) Proposals(status Status) []Proposal {
	var out []Proposal
	for _, p := range a.proposals {
		if p.Status == status {
			out = append(out, *p)
		}
	}
	return out
}

// Len is the number of sessions.
func (a *Agenda) Len() int { return len(a.sessions) }

// Markdown renders the programme day by day, one table per day, times in
// loc. Every string is sanitized.
func (a *Agenda) Markdown(loc *time.Location) string {
	if len(a.sessions) == 0 {
		return ""
	}
	var b strings.Builder
	day := ""
	tracks := a.tracks()
	for _, s := range a.sessions {
		start := s.Start.In(loc)
		if d := start.Format("Monday 2 January"); d != day {
			day = d
			b.WriteString("\n### " + d + "\n\n")
			if tracks > 1 {
				b.WriteString("| Time | Track | Session | Speaker |\n|---|---|---|---|\n")
			} else {
				b.WriteString("| Time | Session | Speaker |\n|---|---|---|\n")
			}
		}
		b.WriteString("| " + start.Format("15:04") + "–" + s.End().In(loc).Format("15:04") + " | ")
		if tracks > 1 {
			b.WriteString(sanitize.TableCell(s.Track) + " | ")
		}
		b.WriteString("**" + sanitize.TableCell(s.Title) + "** | " + sanitize.TableCell(s.Speaker) + " |\n")
	}
	return b.String()
}

func (a *Agenda) tracks() int {
	seen := map[string]bool{}
	for _, s := range a.sessions {
		seen[s.Track] = true
	}
	return len(seen)
}

func (a *Agenda) insert(s *Session) {
	i := len(a.sessions)
	for i > 0 && after(a.sessions[i-1], s) {
		i--
	}
	a.sessions = append(a.sessions, nil)
	copy(a.sessions[i+1:], a.sessions[i:])
	a.sessions[i] = s
}

func after(x, y *Session) bool {
	if !x.Start.Equal(y.Start) {
		return x.Start.After(y.Start)
	}
	return x.Track > y.Track
}

func (a *Agenda) session(id int) *Session {
	for _, s := range a.sessions {
		if s.ID == id {
			return s
		}
	}
	return nil
}

func (a *Agenda) proposal(id int) *Proposal {
	if id < 1 || id > len(a.proposals) {
		return nil
	}
	return a.proposals[id-1]
}

// clean trims s, folds it to one line and caps its length on a rune boundary.
func clean(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= max {
		return s
	}
	cut := 0
	for i := range s {
		if i > max {
			break
		}
		cut = i
	}
	return s[:cut]
}

// ParseID reads a positive id, for callers that take ids as strings.
func ParseID(s string) (int, bool) {
	n, err := strconv.Atoi(strings.TrimSpace(s))
	return n, err == nil && n > 0
}
