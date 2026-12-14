package radar

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

// MaxPathLen is the maximum allowed length of a watched realm path.
const MaxPathLen = 128

// GenesisHash is the 64-zero previous hash used for the first snapshot of a realm.
const GenesisHash = "0000000000000000000000000000000000000000000000000000000000000000"

// Thresholds holds the official Builder Retention Prize thresholds for one checkpoint.
type Thresholds struct {
	Users            int
	DirectTxs        int
	MAU              int
	ReleasesPerMonth int
	UpdatesPerMonth  int
}

// ThresholdsFor returns (thresholds, true) for checkpoint 3 or 6, otherwise (zero, false).
func ThresholdsFor(checkpoint int) (Thresholds, bool) {
	switch checkpoint {
	case 3:
		return Thresholds{
			Users:            50,
			DirectTxs:        500,
			MAU:              20,
			ReleasesPerMonth: 1,
			UpdatesPerMonth:  2,
		}, true
	case 6:
		return Thresholds{
			Users:            100,
			DirectTxs:        1500,
			MAU:              50,
			ReleasesPerMonth: 1,
			UpdatesPerMonth:  2,
		}, true
	default:
		return Thresholds{}, false
	}
}

// Metrics holds the observed and self-reported metrics for a realm at a point in time.
type Metrics struct {
	Users             int
	DirectTxs         int
	MAU               int
	ReleasesThisMonth int
	UpdatesThisMonth  int
	LiveOnMainnet     bool
}

// Item is the evaluation of one criterion against a checkpoint threshold.
type Item struct {
	Name    string
	Have    int
	Need    int
	Pass    bool
	Percent int
}

// Result is the full checkpoint evaluation.
type Result struct {
	Checkpoint int
	Items      []Item
	AllPass    bool
}

// Evaluate checks m against the official thresholds for checkpoint 3 or 6.
func Evaluate(checkpoint int, m Metrics) (Result, bool) {
	t, ok := ThresholdsFor(checkpoint)
	if !ok {
		return Result{}, false
	}

	liveHave := 0
	livePercent := 0
	if m.LiveOnMainnet {
		liveHave = 1
		livePercent = 100
	}

	items := []Item{
		{
			Name:    "Unique addresses",
			Have:    m.Users,
			Need:    t.Users,
			Pass:    m.Users >= t.Users,
			Percent: Percent(m.Users, t.Users),
		},
		{
			Name:    "Direct transactions",
			Have:    m.DirectTxs,
			Need:    t.DirectTxs,
			Pass:    m.DirectTxs >= t.DirectTxs,
			Percent: Percent(m.DirectTxs, t.DirectTxs),
		},
		{
			Name:    "Monthly active addresses",
			Have:    m.MAU,
			Need:    t.MAU,
			Pass:    m.MAU >= t.MAU,
			Percent: Percent(m.MAU, t.MAU),
		},
		{
			Name:    "Releases this month",
			Have:    m.ReleasesThisMonth,
			Need:    t.ReleasesPerMonth,
			Pass:    m.ReleasesThisMonth >= t.ReleasesPerMonth,
			Percent: Percent(m.ReleasesThisMonth, t.ReleasesPerMonth),
		},
		{
			Name:    "Public updates this month",
			Have:    m.UpdatesThisMonth,
			Need:    t.UpdatesPerMonth,
			Pass:    m.UpdatesThisMonth >= t.UpdatesPerMonth,
			Percent: Percent(m.UpdatesThisMonth, t.UpdatesPerMonth),
		},
		{
			Name:    "Live on mainnet",
			Have:    liveHave,
			Need:    1,
			Pass:    m.LiveOnMainnet,
			Percent: livePercent,
		},
	}

	allPass := true
	for _, it := range items {
		if !it.Pass {
			allPass = false
			break
		}
	}

	return Result{
		Checkpoint: checkpoint,
		Items:      items,
		AllPass:    allPass,
	}, true
}

// Percent returns floor(have*100/need), capped at 100, using integer math only.
// If need <= 0 it returns 100. If have <= 0 it returns 0.
func Percent(have, need int) int {
	if need <= 0 {
		return 100
	}
	if have <= 0 {
		return 0
	}
	if have >= need {
		return 100
	}
	return (have * 100) / need
}

// Bar renders a fixed-width ASCII/block progress bar for gnoweb, e.g. Bar(60, 10) == "[██████░░░░]".
func Bar(percent, width int) string {
	if width <= 0 {
		return "[]"
	}
	if percent < 0 {
		percent = 0
	}
	if percent > 100 {
		percent = 100
	}
	filled := (percent * width) / 100
	return "[" + strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + "]"
}

// Snapshot represents one daily on-chain metrics snapshot in a realm's hash chain.
type Snapshot struct {
	Path      string
	Day       int64
	Users     int
	DirectTxs int
	MAU       int
	PrevHash  string
}

// Canonical returns the exact canonical string hashed for a snapshot:
// "radar/v1|<path>|<day>|<users>|<directTxs>|<mau>|<prevHash>"
func Canonical(s Snapshot) string {
	return "radar/v1|" +
		s.Path + "|" +
		strconv.FormatInt(s.Day, 10) + "|" +
		strconv.Itoa(s.Users) + "|" +
		strconv.Itoa(s.DirectTxs) + "|" +
		strconv.Itoa(s.MAU) + "|" +
		s.PrevHash
}

// Hash returns the lowercase hex SHA-256 digest of Canonical(s).
func Hash(s Snapshot) string {
	sum := sha256.Sum256([]byte(Canonical(s)))
	return hex.EncodeToString(sum[:])
}

// ValidatePath accepts only "gno.land/r/" followed by 1 or more segments of [a-z0-9_]
// joined by "/", with total length <= MaxPathLen.
func ValidatePath(path string) error {
	const prefix = "gno.land/r/"
	if len(path) == 0 {
		return errors.New("invalid realm path: path is empty; use gno.land/r/<namespace>/<name>")
	}
	if len(path) > MaxPathLen {
		return errors.New("invalid realm path: exceeds maximum length of " + strconv.Itoa(MaxPathLen) + " characters")
	}
	if !strings.HasPrefix(path, prefix) {
		return errors.New("invalid realm path: must start with gno.land/r/")
	}
	rest := path[len(prefix):]
	if len(rest) == 0 {
		return errors.New("invalid realm path: missing namespace and realm name after gno.land/r/")
	}
	segments := strings.Split(rest, "/")
	for _, seg := range segments {
		if len(seg) == 0 {
			return errors.New("invalid realm path: empty path segment (check for trailing or double slashes)")
		}
		for i := 0; i < len(seg); i++ {
			c := seg[i]
			isLower := c >= 'a' && c <= 'z'
			isDigit := c >= '0' && c <= '9'
			isUnder := c == '_'
			if !isLower && !isDigit && !isUnder {
				return errors.New("invalid realm path: segments may contain only lowercase letters, digits, and underscores")
			}
		}
	}
	return nil
}

// CheckInvariants validates a candidate snapshot against non-negativity, consistency,
// and monotonicity rules relative to prev (which may be nil for the first snapshot).
func CheckInvariants(prev *Snapshot, next Snapshot) error {
	if next.Users < 0 {
		return errors.New("snapshot rejected: users (" + strconv.Itoa(next.Users) + ") cannot be negative")
	}
	if next.DirectTxs < 0 {
		return errors.New("snapshot rejected: direct transactions (" + strconv.Itoa(next.DirectTxs) + ") cannot be negative")
	}
	if next.MAU < 0 {
		return errors.New("snapshot rejected: monthly active addresses (" + strconv.Itoa(next.MAU) + ") cannot be negative")
	}
	if next.Users > next.DirectTxs {
		return errors.New("snapshot rejected: users (" + strconv.Itoa(next.Users) + ") cannot exceed direct transactions (" + strconv.Itoa(next.DirectTxs) + ")")
	}
	if next.MAU > next.Users {
		return errors.New("snapshot rejected: monthly active addresses (" + strconv.Itoa(next.MAU) + ") cannot exceed users (" + strconv.Itoa(next.Users) + ")")
	}
	if prev != nil {
		if next.Day <= prev.Day {
			return errors.New("snapshot rejected: day (" + strconv.FormatInt(next.Day, 10) + ") must be greater than previous day (" + strconv.FormatInt(prev.Day, 10) + ")")
		}
		if next.Users < prev.Users {
			return errors.New("snapshot rejected: users (" + strconv.Itoa(next.Users) + ") cannot decrease below previous snapshot (" + strconv.Itoa(prev.Users) + ")")
		}
		if next.DirectTxs < prev.DirectTxs {
			return errors.New("snapshot rejected: direct transactions (" + strconv.Itoa(next.DirectTxs) + ") cannot decrease below previous snapshot (" + strconv.Itoa(prev.DirectTxs) + ")")
		}
	}
	return nil
}
