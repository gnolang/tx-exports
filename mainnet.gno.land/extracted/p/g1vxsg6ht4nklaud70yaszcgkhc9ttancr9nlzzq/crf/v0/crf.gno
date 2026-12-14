package crf

type entry struct {
	hash     string
	revealed bool
	value    string
}

type Session struct {
	entries map[string]*entry
}

func New() *Session { return &Session{entries: map[string]*entry{}} }

func (s *Session) get(who string) *entry {
	v := s.entries[who]
	if v == nil {
		return nil
	}
	return v
}

func (s *Session) Value(who string) (value string, ok bool) {
	e := s.get(who)
	if e == nil || !e.revealed {
		return "", false
	}
	return e.value, true
}
