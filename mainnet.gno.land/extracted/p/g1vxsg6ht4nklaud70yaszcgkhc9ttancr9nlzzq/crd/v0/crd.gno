package crd

type Phase int

const (
	CommitPhase Phase = iota
	RevealPhase
	ClosedPhase
)

type Session struct {
	CommitEnd int64
	RevealEnd int64
}

func New(now, commitSecs, revealSecs int64) *Session {
	if commitSecs <= 0 || revealSecs <= 0 {
		panic("windows must be positive")
	}
	return &Session{CommitEnd: now + commitSecs, RevealEnd: now + commitSecs + revealSecs}
}

func (s *Session) Phase(now int64) Phase {
	switch {
	case now < s.CommitEnd:
		return CommitPhase
	case now < s.RevealEnd:
		return RevealPhase
	default:
		return ClosedPhase
	}
}
