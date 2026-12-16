package policy

// Settings refusal codes, returned by the validators below.
const (
	BadParams      = "BAD_PARAMS"
	CarveTooLarge  = "CARVE_EXCEEDS_PARENT"
	DepthExceeded  = "DELEGATION_TOO_DEEP"
	MaxDepth       = 3
	MaxWindowCount = 256 // hard ceiling on spends kept per window
)

// Params are a job's spending rules as the owner sets them.
type Params struct {
	Budget       int64
	PerTxCap     int64 // 0: none
	WindowMax    int64 // 0: none
	WindowSecs   int64 // 0: no window
	WindowCount  int   // 0: none
	ApprovalMode string
	Threshold    int64 // only for ApproveAbove
}

// ValidateParams rejects settings that contradict each other, before they
// can lock a job up. It returns "" when the settings are usable.
func ValidateParams(p Params) string {
	switch {
	case p.Budget <= 0:
		return BadParams + ": budget must be positive"
	case p.PerTxCap < 0, p.WindowMax < 0, p.WindowSecs < 0, p.WindowCount < 0, p.Threshold < 0:
		return BadParams + ": limits cannot be negative"
	case p.PerTxCap > p.Budget:
		return BadParams + ": per-payment cap above budget"
	case p.WindowMax > 0 && p.PerTxCap > p.WindowMax:
		return BadParams + ": per-payment cap above window cap, so a full payment could never pass"
	case (p.WindowMax > 0 || p.WindowCount > 0) && p.WindowSecs == 0:
		return BadParams + ": window cap set without a window length"
	case p.WindowCount > MaxWindowCount:
		return BadParams + ": window count above the ceiling"
	case !ValidMode(p.ApprovalMode):
		return BadParams + ": approval mode must be never, above or always"
	case p.ApprovalMode == ApproveAbove && p.Threshold == 0:
		return BadParams + ": mode 'above' needs a threshold; use 'always' to hold every payment"
	}
	return ""
}

// WindowFor builds the rate window for a job's params and recent spends.
// A window with no count limit still gets MaxWindowCount, so the list of
// recent spends a realm keeps is always bounded.
func WindowFor(p Params, recent []Spend) Window {
	count := p.WindowCount
	if p.WindowSecs > 0 && count == 0 {
		count = MaxWindowCount
	}
	return Window{Max: p.WindowMax, Secs: p.WindowSecs, MaxCount: count, Recent: recent}
}

// Carve checks that a helper's limit fits in what its parent has not yet
// used or handed to other helpers. Carving is strict: the parent's Used
// grows by the helper's limit, so siblings can never add up to more than
// the parent. depth is the helper's depth (agents the owner adds are 1).
func Carve(parent Limit, helperMax int64, depth int) string {
	switch {
	case depth > MaxDepth:
		return DepthExceeded
	case helperMax <= 0:
		return BadParams + ": helper limit must be positive"
	case helperMax > parent.Left():
		return CarveTooLarge
	}
	return ""
}
