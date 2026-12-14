package grid_bot

const (
	// Fixed-point price scale: 1_000_000 = 1.000000 base token (wugnot) per 1.000000 quote token (GNS).
	PriceScale int64 = 1_000_000

	// Bounded grid configuration constraints.
	MinGridLevels     int64 = 2
	MaxGridLevels     int64 = 25
	MinOrderBase      int64 = 100_000 // 0.1 wugnot minimum per grid fill
	MaxCooldownBlocks int64 = 10_000
	MaxGridFillsLog         = 32

	// Hysteresis margin when initializing near a grid boundary (25% of step).
	InitBoundaryMarginPct int64 = 25
)

// GridFill records an automated grid order routed through vaults.ExecuteTrade.
type GridFill struct {
	ID          uint64
	BlockHeight int64
	Timestamp   int64
	Caller      address
	ZeroForOne  bool
	GridLevel   int64
	SpotPriceE6 int64
	AmountIn    int64
	AmountOut   int64
}

// GridStrategy stores per-vault autonomous grid trading bounds and trigger state.
type GridStrategy struct {
	VaultID           uint64
	Leader            address
	BaseToken         string
	QuoteToken        string
	LowerPriceE6      int64
	UpperPriceE6      int64
	NumGrids          int64
	OrderSizeBase     int64
	CooldownBlocks    int64
	Active            bool
	NextBuyLevel      int64 // -1 when at or below lowest rung (no lower buy rung)
	NextSellLevel     int64 // -1 when at or above highest rung (no higher sell rung)
	LastFilledLevel   int64
	LastTriggerBlock  int64
	LastSpotPriceE6   int64
	TotalFills        uint64
	Fills             []*GridFill
}

// VaultSnapshot holds parsed top-level state from vaults.GetVaultJSON.
type VaultSnapshot struct {
	ID            uint64
	Name          string
	Leader        address
	Operator      address
	OperatorKind  string
	BaseToken     string
	QuoteToken    string
	Status        string
	TotalNav      int64
	WugnotBalance int64
	GnsBalance    int64
	MaxTradeBps   int64
}

// StepPlan describes whether a grid rebalance can execute at the current block & spot price.
type StepPlan struct {
	ShouldStep    bool
	ZeroForOne    bool
	TargetLevel   int64
	TriggerPrice  int64
	SpotPriceE6   int64
	AmountIn      int64
	Reason        string
}
