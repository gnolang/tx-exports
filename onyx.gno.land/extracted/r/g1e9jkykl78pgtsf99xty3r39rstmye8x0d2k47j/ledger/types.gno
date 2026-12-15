package ledger

import (
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/g1e9jkykl78pgtsf99xty3r39rstmye8x0d2k47j/ringstat"
)

const (
	// MaxDevicesPerOwner bounds per-address registrations to prevent storage spam.
	MaxDevicesPerOwner = 20

	// RingCapacity retains 288 samples per device (24h at 5-minute cadence).
	RingCapacity = 288

	// MaxRecentMeta keeps detailed metadata (block height, payload hash, reporter)
	// for the most recent readings displayed in the device dashboard.
	MaxRecentMeta = 64

	// MaxAnomaliesPerDevice bounds the per-device anomaly log.
	MaxAnomaliesPerDevice = 50

	// MaxBatchSize caps readings accepted in a single SubmitBatch transaction.
	MaxBatchSize = 32

	// MinBlockInterval and MinSubmitIntervalSec enforce per-device rate limiting.
	MinBlockInterval     int64 = 1
	MinSubmitIntervalSec int64 = 5

	MaxNameLen     = 64
	MaxUnitLen     = 16
	MaxLocationLen = 64
	MinHashLen     = 16
	MaxHashLen     = 64

	StatusOK       = "OK"
	StatusAlert    = "ALERT"
	StatusIdle     = "IDLE"
	StatusInactive = "INACTIVE"

	AnomalyBelowMin = "BELOW_MIN"
	AnomalyAboveMax = "ABOVE_MAX"
)

// ReadingRecord stores on-chain provenance metadata for a notarized sample.
type ReadingRecord struct {
	ValueMilli  int64
	Timestamp   int64
	BlockHeight int64
	PayloadHash string
	Reporter    address
	AnomalyKind string
}

// AnomalyRecord captures a threshold breach event for a device.
type AnomalyRecord struct {
	ValueMilli  int64
	MinMilli    int64
	MaxMilli    int64
	Kind        string
	Timestamp   int64
	BlockHeight int64
	PayloadHash string
	Reporter    address
}

// Device holds metadata, authorization, bounded telemetry history, and anomaly
// logs for a single registered IoT sensor.
type Device struct {
	id            string
	name          string
	unit          string
	location      string
	owner         address
	reporter      address
	minMilli      int64
	maxMilli      int64
	active        bool
	createdAt     int64
	createdHeight int64
	lastTimestamp int64
	lastHeight    int64
	hasReading    bool
	activityKey   string

	readings       *ringstat.Buffer
	recent         []ReadingRecord
	anomalies      []AnomalyRecord
	totalAnomalies uint64
}

func (d *Device) status() string {
	if !d.active {
		return StatusInactive
	}
	latest, ok := d.readings.Latest()
	if !ok {
		return StatusIdle
	}
	if latest.Value < d.minMilli || latest.Value > d.maxMilli {
		return StatusAlert
	}
	return StatusOK
}

func (d *Device) appendRecent(rec ReadingRecord) {
	if len(d.recent) < MaxRecentMeta {
		d.recent = append(d.recent, rec)
		return
	}
	copy(d.recent, d.recent[1:])
	d.recent[len(d.recent)-1] = rec
}

func (d *Device) appendAnomaly(rec AnomalyRecord) {
	if len(d.anomalies) < MaxAnomaliesPerDevice {
		d.anomalies = append(d.anomalies, rec)
		return
	}
	copy(d.anomalies, d.anomalies[1:])
	d.anomalies[len(d.anomalies)-1] = rec
}

func validateText(field, raw string, minLen, maxLen int) string {
	s := strings.TrimSpace(raw)
	if !utf8.ValidString(s) {
		panic(field + " must be valid UTF-8")
	}
	runeCount := utf8.RuneCountInString(s)
	if runeCount < minLen {
		panic(field + " is required")
	}
	if runeCount > maxLen {
		panic(field + " exceeds maximum length of " + strconv.Itoa(maxLen))
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			panic(field + " contains forbidden control characters")
		}
	}
	return s
}

func validatePayloadHash(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	if len(s) < MinHashLen || len(s) > MaxHashLen {
		panic("payloadHash must be empty or 16..64 hex characters")
	}
	var out strings.Builder
	out.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c >= '0' && c <= '9', c >= 'a' && c <= 'f':
			out.WriteByte(c)
		case c >= 'A' && c <= 'F':
			out.WriteByte(c + ('a' - 'A'))
		default:
			panic("payloadHash must contain only hexadecimal characters")
		}
	}
	return out.String()
}

func formatValueWithUnit(milli int64, unit string) string {
	return ringstat.FormatMilli(milli) + " " + unit
}

func formatUTC(unixSec int64) string {
	if unixSec == 0 {
		return "—"
	}
	return time.Unix(unixSec, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func shortHash(h string) string {
	if h == "" {
		return "—"
	}
	if len(h) <= 16 {
		return h
	}
	return h[:10] + "..." + h[len(h)-6:]
}

func jsonEscape(s string) string {
	var sb strings.Builder
	sb.Grow(len(s) + 4)
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}
