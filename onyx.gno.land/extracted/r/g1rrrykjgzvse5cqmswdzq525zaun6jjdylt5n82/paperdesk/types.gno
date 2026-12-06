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
