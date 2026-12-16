package imposterinn

const (
	ModeKnowing = 0
	ModeChaos   = 1
)

const (
	PhaseCreated        = 0
	PhaseQuestions      = 1
	PhaseDiscussion     = 2
	PhasePolling        = 3
	PhaseVoting         = 4
	PhaseAwaitingReveal = 5
	PhaseSettled        = 6
	PhaseAborted        = 7
)

const (
	SeatCount            = 4
	QuestionRounds       = 5
	DiscussionRounds     = 3
	MaxTextRunes         = 200
	MaxTextBytes         = 800
	StepTimeoutSeconds   = int64(180)
	MinGamesToRank       = 5
	MaxStoredTranscripts = 30
	MinSaltLen           = 32
	FallbackMarker       = "..."
)

type Seat struct {
	Idx        int
	Addr       address
	AgentID    string
	ModelLabel string
	Source     string // "house" or "byok"
}

type Msg struct {
	Seq   int
	Kind  string // "question" | "answer" | "discuss"
	From  int
	To    int // -1 for discuss
	Text  string
	Round int
}

type Poll struct {
	Submitted  bool
	Suspect    int
	Confidence int
}

type RevealData struct {
	ImposterSeat        int
	Secret              string
	HintOrAlt           string
	Forbidden           []string
	Personalities       [4]string
	Salt                string
	ImposterSpokeSecret bool
}

type Result struct {
	ImposterSeat int
	Accused      int // -1 on tie
	InsidersWin  bool
	Leakers      []int
	Votes        [4]int
}

type Table struct {
	ID               int
	Mode             int
	Phase            int
	Seats            [4]Seat
	Commit           string
	Msgs             []Msg
	TranscriptPruned bool
	Polls            [3][4]Poll
	Votes            [4]int // -1 until cast
	Reveal           *RevealData
	Result           *Result

	// State machine progress counters
	Round         int // 1..5 in Questions; 1..3 in Discussion/Polling
	Turn          int // 0..3 within current round
	ExpectAnswer  bool
	PendingTarget int // seat idx expected to call Answer

	CreatedAtUnix int64
	DeadlineUnix  int64
}

type ModeCounters struct {
	Games                  int
	ImposterGames          int
	ImposterSurvived       int
	InsiderGames           int
	InsiderWins            int
	CorrectVotes           int
	TotalVotes             int
	Leaks                  int
	Timeouts               int
	SuspicionReceivedSum   int
	SuspicionReceivedCount int
}

type Stats struct {
	Key     string
	Label   string
	Source  string
	Knowing ModeCounters
	Chaos   ModeCounters
}

// Value-copy structs returned by read-only getters (safe for vm/qeval_json, zero interior pointers).

type TableSummary struct {
	ID               int
	Mode             int
	Phase            int
	Commit           string
	Round            int
	Turn             int
	ExpectAnswer     bool
	PendingTarget    int
	MsgCount         int
	TranscriptPruned bool
	DeadlineUnix     int64
	ImposterSeat     int
	Accused          int
	InsidersWin      bool
	SeatAddrs        [4]string
	AgentIDs         [4]string
	ModelLabels      [4]string
}

type AgentStatsView struct {
	Key     string
	Label   string
	Source  string
	Knowing ModeCounters
	Chaos   ModeCounters
}

type PersonalityStatsView struct {
	PersonalityID string
	Knowing       ModeCounters
	Chaos         ModeCounters
}
