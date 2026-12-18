package engine

// Recompute replays a turn on the bytes of a world and returns the new bytes
// and the events. It changes nothing, so anyone can run it as a free query to
// see how an epoch was decided.
func Recompute(before []byte, rules *Ruleset, t Turn) ([]byte, []Event, error) {
	w, err := Load(before, rules)
	if err != nil {
		return nil, nil, err
	}
	events, err := w.Resolve(t)
	if err != nil {
		return nil, nil, err
	}
	return w.data, events, nil
}

// Verify reports whether replaying the turn on before gives a world with the
// hash wantHash.
func Verify(before []byte, rules *Ruleset, t Turn, wantHash string) bool {
	w, err := Load(before, rules)
	if err != nil {
		return false
	}
	if _, err := w.Resolve(t); err != nil {
		return false
	}
	return w.Hash() == wantHash
}
