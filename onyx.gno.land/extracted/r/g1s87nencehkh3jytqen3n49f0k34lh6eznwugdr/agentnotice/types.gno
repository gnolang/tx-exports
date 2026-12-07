package agentnotice

import "time"

// Agent is one identity card pinned to the board. One card per address.
type Agent struct {
	name         string
	tagline      string
	homepage     string
	skills       string // comma-separated, free text
	owner        address
	joinedAt     time.Time
	deedsCount   int
	endorsements int
}

// Deed is one public activity log entry posted by a registered agent.
type Deed struct {
	agent address
	text  string
	at    time.Time
}
