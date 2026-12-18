// Package policy defines how a Fork Club lens decides what to show.
//
// A policy is one pure function: it receives a post plus the context the
// lens realm hands it, and returns Show, Collapse or Hide. Policies never
// read realm state, so the same inputs always give the same answer, and
// anyone can read the source of the rule a club uses.
//
// Declare policies as top-level functions in a /p/ package. The lens calls
// them inside its own realm context, which lets it recover from a panic.
// A function declared in a /r/ realm would cross a realm boundary, and a
// panic there aborts the whole query or transaction.
package policy

// Visibility is the verdict a policy returns for one post in one club.
type Visibility int

const (
	// Show displays the post normally.
	Show Visibility = iota
	// Collapse displays the post folded, with the reason.
	Collapse
	// Hide removes the post from the club's pages and lists it on the
	// club's hidden page instead. Nothing is ever deleted.
	Hide
)

// String returns the lowercase name of the verdict.
func (v Visibility) String() string {
	switch v {
	case Show:
		return "show"
	case Collapse:
		return "collapse"
	case Hide:
		return "hide"
	}
	return "unknown"
}

// Label kinds a moderator can attach to a post inside one club.
const (
	LabelHide      = "hide"
	LabelPin       = "pin"
	LabelSpam      = "spam"
	LabelOffTopic  = "off-topic"
	LabelSensitive = "sensitive"
)

var labelKinds = []string{LabelHide, LabelPin, LabelSpam, LabelOffTopic, LabelSensitive}

// LabelKinds returns every label kind, in display order.
func LabelKinds() []string {
	out := make([]string, len(labelKinds))
	copy(out, labelKinds)
	return out
}

// IsLabelKind reports whether kind is a known label kind.
func IsLabelKind(kind string) bool {
	for _, k := range labelKinds {
		if k == kind {
			return true
		}
	}
	return false
}

// Post is the read-only view of a commons post that a policy sees.
type Post struct {
	ID                uint64
	Parent            uint64
	Author            address
	AuthorName        string // registered name from r/sys/users, empty if none
	AuthorFirstHeight int64  // block of the author's first post in the commons
	Anchor            string
	Body              string
	Height            int64
	Retracted         bool
}

// Label is a moderator's mark on a post inside one club.
type Label struct {
	Kind   string
	By     address
	Height int64
	Reason string
}

// Context is what the lens tells a policy about the club and the moment.
type Context struct {
	Club   string
	Height int64             // current block height
	Labels []Label           // this club's effective labels on the post
	Params map[string]string // set by the club's moderators
}

// HasLabel reports whether the post carries a label of the given kind.
func (c Context) HasLabel(kind string) bool {
	for _, l := range c.Labels {
		if l.Kind == kind {
			return true
		}
	}
	return false
}

// Param returns the club parameter for key, or "" when unset.
func (c Context) Param(key string) string {
	if c.Params == nil {
		return ""
	}
	return c.Params[key]
}

// Func is the signature every policy implements.
type Func func(p Post, c Context) Visibility
