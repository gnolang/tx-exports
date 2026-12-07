package liveprobe

// Ping is the smallest call that shows a package is live rather than parked:
// it returns a constant, so a successful qeval proves the package typechecked,
// was enabled by the approver and is importable — not merely stored.
func Ping() string { return "pong" }
