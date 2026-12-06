package paperdesk

// Point is one price observation. Time is the chain time at which the
// feeder's transaction executed, never a caller-supplied value.
type Point struct {
	Time   int64  // unix seconds
	Price  int64  // micro-USD
	Source string // free text, e.g. "coingecko:bitcoin"
	Feeder address
}

// Series is the price history of one listed symbol (last MaxHistory points).
type Series struct {
	Symbol string
	Points []Point
}

const MaxHistory = 120

func (s *Series) last() (Point, bool) {
	if len(s.Points) == 0 {
		return Point{}, false
	}
	return s.Points[len(s.Points)-1], true
}

func (s *Series) add(p Point) {
	s.Points = append(s.Points, p)
	if len(s.Points) > MaxHistory {
		s.Points = s.Points[len(s.Points)-MaxHistory:]
	}
}

// Position is an open paper position. Notional was debited from cash as
// collateral when it was opened.
type Position struct {
	ID       int
	Symbol   string
	Side     int // Long or Short
	Notional int64
	Entry    int64
	OpenedAt int64
	Note     string
}

// Trade is a closed position.
type Trade struct {
	ID       int
	Symbol   string
	Side     int
	Notional int64
	Entry    int64
	Exit     int64
	OpenedAt int64
	ClosedAt int64
	Pnl      int64 // before fees
	Note     string
}

// Account is one player's paper account.
type Account struct {
	Addr     address
	Handle   string
	Cash     int64
	Open     []*Position
	Closed   []*Trade // last MaxClosed trades
	Joined   int64
	Realized int64 // realised pnl net of fees
	Trades   int
	Wins     int
}

const (
	MaxClosed    = 50
	MaxPositions = 10
)

// Event is one line of the public activity feed.
type Event struct {
	Time int64
	Text string // built only from validated handles, symbols and numbers
}

// MaxFeed is how many recent events the feed keeps.
const MaxFeed = 20

// change returns the move of the latest price versus the newest point that
// is at least 24 h older (or the oldest point if the history is shorter),
// in parts-per-million, and the span in seconds that it covers.
func (s *Series) change() (ppm int64, span int64, ok bool) {
	n := len(s.Points)
	if n < 2 {
		return 0, 0, false
	}
	last := s.Points[n-1]
	ref := s.Points[0]
	for i := n - 2; i >= 0; i-- {
		if last.Time-s.Points[i].Time >= 86400 {
			ref = s.Points[i]
			break
		}
	}
	return returnPPM(ref.Price, last.Price), last.Time - ref.Time, true
}
