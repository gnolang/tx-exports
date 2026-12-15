// Package ledger implements the DeviceLedger on-chain IoT sensor notary and
// live gnoweb telemetry dashboard realm.
package ledger

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1e9jkykl78pgtsf99xty3r39rstmye8x0d2k47j/ringstat"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	realmPkgPath string

	nextDeviceID   seqid.ID
	activitySeq    seqid.ID
	devicesByID    = avl.NewTree() // id -> *Device
	ownerDevices   = avl.NewTree() // owner + ":" + id -> id
	ownerCounts    = avl.NewTree() // owner -> int
	recentActivity = avl.NewTree() // activitySeq.String() -> id

	totalReadings  uint64
	totalAnomalies uint64
)

func init(cur realm) {
	realmPkgPath = cur.PkgPath()
	initRouter()
}

// assertCaller validates the live realm token and returns the immediate caller
// address (cur.Previous().Address(), per Gno v1.8 security patterns).
func assertCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm context")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("invalid caller address")
	}
	return caller
}

func getDeviceOrPanic(id string) *Device {
	raw := devicesByID.Get(strings.TrimSpace(id))
	if raw == nil {
		panic("device not found: " + id)
	}
	return raw.(*Device)
}

func assertOwner(cur realm, d *Device) address {
	caller := assertCaller(cur)
	if caller != d.owner {
		panic("unauthorized: owner only")
	}
	return caller
}

func assertSubmitter(cur realm, d *Device) address {
	caller := assertCaller(cur)
	if caller != d.owner && (d.reporter == "" || caller != d.reporter) {
		panic("unauthorized: owner or designated reporter only")
	}
	return caller
}

func touchActivity(d *Device) {
	if d.activityKey != "" {
		recentActivity.Remove(d.activityKey)
	}
	key := activitySeq.Next().String()
	d.activityKey = key
	recentActivity.Set(key, d.id)
}

func ownerDeviceCount(owner address) int {
	raw := ownerCounts.Get(owner.String())
	if raw == nil {
		return 0
	}
	return raw.(int)
}

// RegisterDevice registers a new IoT sensor owned by the immediate caller and
// returns its unique URL-safe device ID.
func RegisterDevice(cur realm, name, unit, location string, minMilli, maxMilli int64) string {
	owner := assertCaller(cur)

	cleanName := validateText("name", name, 1, MaxNameLen)
	cleanUnit := validateText("unit", unit, 1, MaxUnitLen)
	cleanLoc := validateText("location", location, 0, MaxLocationLen)
	if minMilli > maxMilli {
		panic("minMilli cannot exceed maxMilli")
	}

	curCount := ownerDeviceCount(owner)
	if curCount >= MaxDevicesPerOwner {
		panic("device limit reached: max " + strconv.Itoa(MaxDevicesPerOwner) + " devices per owner")
	}

	id := "dev-" + nextDeviceID.Next().String()
	nowSec := time.Now().Unix()
	height := runtime.ChainHeight()

	d := &Device{
		id:            id,
		name:          cleanName,
		unit:          cleanUnit,
		location:      cleanLoc,
		owner:         owner,
		minMilli:      minMilli,
		maxMilli:      maxMilli,
		active:        true,
		createdAt:     nowSec,
		createdHeight: height,
		readings:      ringstat.New(RingCapacity),
	}

	devicesByID.Set(id, d)
	ownerDevices.Set(owner.String()+":"+id, id)
	ownerCounts.Set(owner.String(), curCount+1)
	touchActivity(d)

	chain.Emit(
		"DeviceRegistered",
		"id", id,
		"owner", owner.String(),
		"name", cleanName,
		"unit", cleanUnit,
		"min_milli", strconv.FormatInt(minMilli, 10),
		"max_milli", strconv.FormatInt(maxMilli, 10),
	)

	return id
}

// SetReporter sets or clears (when reporter == "") the delegated gateway key
// allowed to submit readings for a device. Owner only.
func SetReporter(cur realm, id string, reporter address) {
	d := getDeviceOrPanic(id)
	assertOwner(cur, d)

	if reporter != "" && !reporter.IsValid() {
		panic("invalid reporter address")
	}
	d.reporter = reporter

	chain.Emit(
		"ReporterUpdated",
		"id", d.id,
		"reporter", reporter.String(),
	)
}

// SetThresholds updates the normal operating range [minMilli, maxMilli] for
// anomaly detection. Owner only.
func SetThresholds(cur realm, id string, minMilli, maxMilli int64) {
	d := getDeviceOrPanic(id)
	assertOwner(cur, d)

	if minMilli > maxMilli {
		panic("minMilli cannot exceed maxMilli")
	}
	d.minMilli = minMilli
	d.maxMilli = maxMilli

	chain.Emit(
		"ThresholdsUpdated",
		"id", d.id,
		"min_milli", strconv.FormatInt(minMilli, 10),
		"max_milli", strconv.FormatInt(maxMilli, 10),
	)
}

// RenameDevice updates the human-readable name of a device. Owner only.
func RenameDevice(cur realm, id, name string) {
	d := getDeviceOrPanic(id)
	assertOwner(cur, d)

	cleanName := validateText("name", name, 1, MaxNameLen)
	d.name = cleanName

	chain.Emit(
		"DeviceRenamed",
		"id", d.id,
		"name", cleanName,
	)
}

// DeactivateDevice disables further reading submissions for a device while
// preserving its historical ledger and audit trail. Owner only.
func DeactivateDevice(cur realm, id string) {
	d := getDeviceOrPanic(id)
	assertOwner(cur, d)

	if !d.active {
		panic("device is already deactivated")
	}
	d.active = false

	chain.Emit("DeviceDeactivated", "id", d.id)
}

// ReactivateDevice re-enables reading submissions for a previously deactivated
// device. Owner only.
func ReactivateDevice(cur realm, id string) {
	d := getDeviceOrPanic(id)
	assertOwner(cur, d)

	if d.active {
		panic("device is already active")
	}
	d.active = true

	chain.Emit("DeviceReactivated", "id", d.id)
}

func checkRateLimit(d *Device, height, nowSec int64) {
	if !d.hasReading {
		return
	}
	if height-d.lastHeight < MinBlockInterval {
		panic("rate limit: wait at least 1 block between submissions")
	}
	if nowSec-d.lastTimestamp < MinSubmitIntervalSec {
		panic("rate limit: minimum interval of 5s between submissions not met")
	}
}

func recordSample(d *Device, caller address, valueMilli, nowSec, height int64, payloadHash string) {
	d.readings.Push(valueMilli, nowSec)
	totalReadings++

	anomalyKind := ""
	if valueMilli < d.minMilli {
		anomalyKind = AnomalyBelowMin
	} else if valueMilli > d.maxMilli {
		anomalyKind = AnomalyAboveMax
	}

	d.appendRecent(ReadingRecord{
		ValueMilli:  valueMilli,
		Timestamp:   nowSec,
		BlockHeight: height,
		PayloadHash: payloadHash,
		Reporter:    caller,
		AnomalyKind: anomalyKind,
	})

	chain.Emit(
		"Reading",
		"id", d.id,
		"value_milli", strconv.FormatInt(valueMilli, 10),
		"unit", d.unit,
		"timestamp", strconv.FormatInt(nowSec, 10),
		"height", strconv.FormatInt(height, 10),
		"payload_hash", payloadHash,
		"reporter", caller.String(),
	)

	if anomalyKind != "" {
		d.totalAnomalies++
		totalAnomalies++
		d.appendAnomaly(AnomalyRecord{
			ValueMilli:  valueMilli,
			MinMilli:    d.minMilli,
			MaxMilli:    d.maxMilli,
			Kind:        anomalyKind,
			Timestamp:   nowSec,
			BlockHeight: height,
			PayloadHash: payloadHash,
			Reporter:    caller,
		})
		chain.Emit(
			"Anomaly",
			"id", d.id,
			"value_milli", strconv.FormatInt(valueMilli, 10),
			"min_milli", strconv.FormatInt(d.minMilli, 10),
			"max_milli", strconv.FormatInt(d.maxMilli, 10),
			"kind", anomalyKind,
			"timestamp", strconv.FormatInt(nowSec, 10),
			"height", strconv.FormatInt(height, 10),
			"payload_hash", payloadHash,
		)
	}
}

// Submit notarizes a single milli-unit sensor reading and optional hex payload
// hash on-chain. Caller must be the device owner or its designated reporter.
func Submit(cur realm, id string, valueMilli int64, payloadHash string) {
	d := getDeviceOrPanic(id)
	caller := assertSubmitter(cur, d)
	if !d.active {
		panic("device is deactivated")
	}

	cleanHash := validatePayloadHash(payloadHash)
	height := runtime.ChainHeight()
	nowSec := time.Now().Unix()
	checkRateLimit(d, height, nowSec)

	recordSample(d, caller, valueMilli, nowSec, height, cleanHash)
	d.lastHeight = height
	d.lastTimestamp = nowSec
	d.hasReading = true
	touchActivity(d)
}

// SubmitBatch notarizes a comma-separated list of milli-unit integer readings
// (1..MaxBatchSize) in a single transaction, checking thresholds for every
// sample and enforcing the per-device rate limit once per batch.
func SubmitBatch(cur realm, id, valuesCSV string) int {
	d := getDeviceOrPanic(id)
	caller := assertSubmitter(cur, d)
	if !d.active {
		panic("device is deactivated")
	}

	raw := strings.TrimSpace(valuesCSV)
	if raw == "" {
		panic("valuesCSV cannot be empty")
	}
	parts := strings.Split(raw, ",")
	if len(parts) > MaxBatchSize {
		panic("batch exceeds max size of " + strconv.Itoa(MaxBatchSize))
	}

	parsed := make([]int64, len(parts))
	for i, p := range parts {
		token := strings.TrimSpace(p)
		val, err := strconv.ParseInt(token, 10, 64)
		if err != nil {
			panic("invalid integer in valuesCSV at index " + strconv.Itoa(i))
		}
		parsed[i] = val
	}

	height := runtime.ChainHeight()
	nowSec := time.Now().Unix()
	checkRateLimit(d, height, nowSec)

	for _, val := range parsed {
		recordSample(d, caller, val, nowSec, height, "")
	}
	d.lastHeight = height
	d.lastTimestamp = nowSec
	d.hasReading = true
	touchActivity(d)
	return len(parsed)
}

// --- Read-Only Getters ---

// DeviceCount returns the total number of registered devices.
func DeviceCount() int {
	return devicesByID.Size()
}

// TotalReadings returns the cumulative count of notarized readings across all devices.
func TotalReadings() uint64 {
	return totalReadings
}

// TotalAnomalies returns the cumulative count of threshold breaches across all devices.
func TotalAnomalies() uint64 {
	return totalAnomalies
}

// DeviceExists reports whether a device with the given ID is registered.
func DeviceExists(id string) bool {
	return devicesByID.Has(strings.TrimSpace(id))
}

// OwnerDeviceCount returns the number of devices owned by owner.
func OwnerDeviceCount(owner address) int {
	return ownerDeviceCount(owner)
}

// OwnerDeviceIDs returns all device IDs owned by owner in ascending ID order.
func OwnerDeviceIDs(owner address) []string {
	prefix := owner.String() + ":"
	// End key uses ';' which is ASCII 59 (immediately after ':' which is 58).
	end := owner.String() + ";"
	var ids []string
	ownerDevices.Iterate(prefix, end, func(_ string, val any) bool {
		ids = append(ids, val.(string))
		return false
	})
	return ids
}

// LatestJSON returns a compact JSON object with a device's latest reading,
// statistics, thresholds, status, and provenance metadata for off-chain tools.
func LatestJSON(id string) string {
	raw := devicesByID.Get(strings.TrimSpace(id))
	if raw == nil {
		return `{"error":"device not found"}`
	}
	d := raw.(*Device)

	var sb strings.Builder
	sb.WriteString(`{"id":"`)
	sb.WriteString(jsonEscape(d.id))
	sb.WriteString(`","name":"`)
	sb.WriteString(jsonEscape(d.name))
	sb.WriteString(`","unit":"`)
	sb.WriteString(jsonEscape(d.unit))
	sb.WriteString(`","location":"`)
	sb.WriteString(jsonEscape(d.location))
	sb.WriteString(`","owner":"`)
	sb.WriteString(jsonEscape(d.owner.String()))
	sb.WriteString(`","reporter":"`)
	sb.WriteString(jsonEscape(d.reporter.String()))
	sb.WriteString(`","active":`)
	if d.active {
		sb.WriteString("true")
	} else {
		sb.WriteString("false")
	}
	sb.WriteString(`,"status":"`)
	sb.WriteString(d.status())
	sb.WriteString(`","threshold_min_milli":`)
	sb.WriteString(strconv.FormatInt(d.minMilli, 10))
	sb.WriteString(`,"threshold_max_milli":`)
	sb.WriteString(strconv.FormatInt(d.maxMilli, 10))
	sb.WriteString(`,"window_count":`)
	sb.WriteString(strconv.Itoa(d.readings.Count()))
	sb.WriteString(`,"total_readings":`)
	sb.WriteString(strconv.FormatUint(d.readings.TotalCount(), 10))
	sb.WriteString(`,"total_anomalies":`)
	sb.WriteString(strconv.FormatUint(d.totalAnomalies, 10))

	if latest, ok := d.readings.Latest(); ok {
		minV, _ := d.readings.Min()
		maxV, _ := d.readings.Max()
		meanV, _ := d.readings.Mean()
		ewmaV, _ := d.readings.EWMA()

		lastHash := ""
		if len(d.recent) > 0 {
			lastHash = d.recent[len(d.recent)-1].PayloadHash
		}

		sb.WriteString(`,"latest_milli":`)
		sb.WriteString(strconv.FormatInt(latest.Value, 10))
		sb.WriteString(`,"latest_formatted":"`)
		sb.WriteString(jsonEscape(formatValueWithUnit(latest.Value, d.unit)))
		sb.WriteString(`","timestamp":`)
		sb.WriteString(strconv.FormatInt(latest.Timestamp, 10))
		sb.WriteString(`,"block_height":`)
		sb.WriteString(strconv.FormatInt(d.lastHeight, 10))
		sb.WriteString(`,"payload_hash":"`)
		sb.WriteString(jsonEscape(lastHash))
		sb.WriteString(`","min_milli":`)
		sb.WriteString(strconv.FormatInt(minV, 10))
		sb.WriteString(`,"max_milli":`)
		sb.WriteString(strconv.FormatInt(maxV, 10))
		sb.WriteString(`,"mean_milli":`)
		sb.WriteString(strconv.FormatInt(meanV, 10))
		sb.WriteString(`,"ewma_milli":`)
		sb.WriteString(strconv.FormatInt(ewmaV, 10))
	} else {
		sb.WriteString(`,"latest_milli":null`)
	}

	sb.WriteByte('}')
	return sb.String()
}

// SummaryJSON returns global network telemetry counts as a JSON string.
func SummaryJSON() string {
	activeDevices := 0
	activeAlerts := 0
	devicesByID.Iterate("", "", func(_ string, val any) bool {
		d := val.(*Device)
		if d.active {
			activeDevices++
		}
		if d.status() == StatusAlert {
			activeAlerts++
		}
		return false
	})

	var sb strings.Builder
	sb.WriteString(`{"devices":`)
	sb.WriteString(strconv.Itoa(devicesByID.Size()))
	sb.WriteString(`,"active_devices":`)
	sb.WriteString(strconv.Itoa(activeDevices))
	sb.WriteString(`,"active_alerts":`)
	sb.WriteString(strconv.Itoa(activeAlerts))
	sb.WriteString(`,"total_readings":`)
	sb.WriteString(strconv.FormatUint(totalReadings, 10))
	sb.WriteString(`,"total_anomalies":`)
	sb.WriteString(strconv.FormatUint(totalAnomalies, 10))
	sb.WriteByte('}')
	return sb.String()
}
