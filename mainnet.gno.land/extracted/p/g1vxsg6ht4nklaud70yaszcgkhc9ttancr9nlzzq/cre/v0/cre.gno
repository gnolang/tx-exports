package cre

type Session struct {
	order []address
}

func (s *Session) Add(who address) { s.order = append(s.order, who) }

func (s *Session) Count() int { return len(s.order) }

func (s *Session) Players() []address {
	out := make([]address, len(s.order))
	copy(out, s.order)
	return out
}
