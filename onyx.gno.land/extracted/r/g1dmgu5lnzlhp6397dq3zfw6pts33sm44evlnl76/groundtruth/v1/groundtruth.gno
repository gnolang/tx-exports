package groundtruth

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/groundtruth/attest"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MinWitnessStakeUgnot int64 = 1_000_000 // 1 GNOT
	MaxHeightWindow      int64 = 256
	MaxHeightDrift       int64 = 64
	MaxRenderRows        int   = 20
	SlashBountyBps       int64 = 2000 // 20% to disputer, 80% locked in realm
)

type Sensor struct {
	ID           string
	Owner        address
	Metric       string
	Unit         string
	MinInterval  int64
	MinWitnesses int
	LastHeight   int64
}

type Witness struct {
	SensorID         string
	Addr             address
	StakeUgnot       int64
	Slashed          bool
	AcceptedCount    int64
	ConflictCount    int64
	LastSubmitHeight int64
}

type storedReading struct {
	Reading attest.Reading
	Digest  [32]byte
}

type BatchRecord struct {
	SensorID   string
	Witness    address
	RootHex    string
	Count      int
	FromHeight int64
	ToHeight   int64
}

type Conflict struct {
	First    attest.Reading
	Second   attest.Reading
	Resolved bool
}

var (
	sensors         *avl.Tree // sensorID -> *Sensor
	sensorOrder     []string
	witnesses       *avl.Tree // sensorID + "/" + addr -> *Witness
	sensorWitnesses *avl.Tree // sensorID -> []address
	readings        *avl.Tree // attest.Slot.Key() -> *storedReading
	conflicts       *avl.Tree // attest.Slot.Key() -> *Conflict
	batches         *avl.Tree // sensorID + "/" + addr + "/" + from-to -> *BatchRecord
)

func init() {
	sensors = avl.NewTree()
	witnesses = avl.NewTree()
	sensorWitnesses = avl.NewTree()
	readings = avl.NewTree()
	conflicts = avl.NewTree()
	batches = avl.NewTree()
}

func witnessKey(sensorID string, w address) string {
	return sensorID + "/" + w.String()
}

// RegisterSensor registers a new physical sensor feed.
// minWitnesses sets the per-height quorum (defaults to 1 if <= 0; use >= 3 for liar resistance).
func RegisterSensor(cur realm, sensorID string, metric string, unit string, minInterval int64, minWitnesses int) {
	if sensorID == "" || metric == "" || unit == "" || minInterval < 0 {
		panic("invalid sensor parameters")
	}
	if minWitnesses <= 0 {
		minWitnesses = 1
	}
	if minWitnesses > attest.MaxWitnesses {
		panic("minWitnesses exceeds MaxWitnesses")
	}
	if sensors.Has(sensorID) {
		panic("sensor already registered")
	}
	caller := cur.Previous().Address()
	sensors.Set(sensorID, &Sensor{
		ID:           sensorID,
		Owner:        caller,
		Metric:       metric,
		Unit:         unit,
		MinInterval:  minInterval,
		MinWitnesses: minWitnesses,
	})
	sensorWitnesses.Set(sensorID, []address{})
	sensorOrder = append(sensorOrder, sensorID)
}

// RegisterWitness bonds at least MinWitnessStakeUgnot for a witness on a sensor.
// Only the sensor owner may admit witnesses, preventing Sybil median attacks.
func RegisterWitness(cur realm, sensorID string, witnessAddr address) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call accepted")
	}
	rawS := sensors.Get(sensorID)
	if rawS == nil {
		panic("unknown sensor")
	}
	s := rawS.(*Sensor)
	if cur.Previous().Address() != s.Owner {
		panic("only sensor owner may register witnesses")
	}
	if !witnessAddr.IsValid() {
		panic("invalid witness address")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < MinWitnessStakeUgnot {
		panic("insufficient witness stake")
	}

	wKey := witnessKey(sensorID, witnessAddr)
	if witnesses.Has(wKey) {
		panic("witness already registered")
	}

	rawList := sensorWitnesses.Get(sensorID)
	list := rawList.([]address)
	if len(list) >= attest.MaxWitnesses {
		panic("max witnesses reached for sensor")
	}

	witnesses.Set(wKey, &Witness{
		SensorID:   sensorID,
		Addr:       witnessAddr,
		StakeUgnot: sent,
	})
	sensorWitnesses.Set(sensorID, append(list, witnessAddr))
}

// SubmitReading records an attested reading from a registered, unslashed witness.
// Identical replays in the same (sensor, witness, height) slot are idempotent;
// conflicting commitments are stored via keyed AVL lookup (O(log n)).
func SubmitReading(cur realm, sensorID string, valueMilli int64, height int64, nonce int64) string {
	caller := cur.Previous().Address()
	wKey := witnessKey(sensorID, caller)
	rawW := witnesses.Get(wKey)
	if rawW == nil {
		panic("caller is not a registered witness")
	}
	w := rawW.(*Witness)
	if w.Slashed {
		panic("witness is slashed")
	}

	nowHeight := runtime.ChainHeight()
	if !attest.ValidHeight(height, nowHeight, MaxHeightDrift) {
		panic("invalid reading height")
	}

	r := attest.Reading{
		SensorID:   sensorID,
		Witness:    caller.String(),
		Height:     height,
		ValueMilli: valueMilli,
		Nonce:      nonce,
	}
	if !r.Valid() {
		panic("invalid reading")
	}

	slotKey := r.Slot().Key()
	if conflicts.Has(slotKey) {
		panic("slot already has recorded conflict")
	}
	if rawPrev := readings.Get(slotKey); rawPrev != nil {
		prev := rawPrev.(*storedReading)
		if !attest.IsEquivocation(prev.Reading, r) {
			return "OK: idempotent replay"
		}
		conflicts.Set(slotKey, &Conflict{
			First:  prev.Reading,
			Second: r,
		})
		return "CONFLICT_RECORDED: ready for dispute"
	}

	rawS := sensors.Get(sensorID)
	var minInterval int64
	if rawS != nil {
		minInterval = rawS.(*Sensor).MinInterval
	}
	if minInterval > 0 && w.LastSubmitHeight > 0 && height < w.LastSubmitHeight+minInterval {
		panic("reading violates sensor MinInterval")
	}

	readings.Set(slotKey, &storedReading{
		Reading: r,
		Digest:  r.Digest(),
	})
	w.AcceptedCount++
	if height > w.LastSubmitHeight {
		w.LastSubmitHeight = height
	}

	if rawS != nil {
		s := rawS.(*Sensor)
		if height > s.LastHeight {
			s.LastHeight = height
		}
	}
	return "OK: recorded"
}

// DisputeEquivocation slashes a witness strictly from on-chain conflict evidence
// recorded when the witness submitted two differing readings for the same slot.
// The caller supplies only coordinates, preventing any framing attack.
func DisputeEquivocation(cur realm, sensorID string, witnessAddr address, height int64) string {
	wKey := witnessKey(sensorID, witnessAddr)
	rawW := witnesses.Get(wKey)
	if rawW == nil {
		panic("unknown witness")
	}
	w := rawW.(*Witness)
	if w.Slashed {
		panic("witness already slashed")
	}

	slotKey := attest.Slot{
		SensorID: sensorID,
		Witness:  witnessAddr.String(),
		Height:   height,
	}.Key()
	rawC := conflicts.Get(slotKey)
	if rawC == nil {
		panic("no equivocation conflict recorded for slot")
	}
	c := rawC.(*Conflict)
	if c.Resolved {
		panic("conflict already resolved")
	}
	if !attest.IsEquivocation(c.First, c.Second) {
		panic("stored pair is not an equivocation")
	}

	c.Resolved = true
	slashWitness(cur, w, cur.Previous().Address())
	return "SLASHED: equivocation proven"
}

func slashWitness(cur realm, w *Witness, disputer address) {
	stake := w.StakeUgnot
	w.Slashed = true
	w.ConflictCount++
	w.StakeUgnot = 0

	if stake <= 0 || !disputer.IsValid() || disputer == w.Addr {
		return
	}
	bounty := (stake * SlashBountyBps) / 10000
	if bounty > 0 {
		banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		banker_.SendCoins(cur.Address(), disputer, chain.NewCoins(chain.NewCoin("ugnot", bounty)))
	}
}

// SubmitBatch records a Merkle batch root for a bounded batch (<= MaxBatchSize).
func SubmitBatch(cur realm, sensorID string, rootHex string, count int, fromHeight int64, toHeight int64) {
	caller := cur.Previous().Address()
	wKey := witnessKey(sensorID, caller)
	rawW := witnesses.Get(wKey)
	if rawW == nil {
		panic("caller is not a registered witness")
	}
	if rawW.(*Witness).Slashed {
		panic("witness is slashed")
	}
	if count <= 0 || count > attest.MaxBatchSize || fromHeight <= 0 || toHeight < fromHeight {
		panic("invalid batch parameters")
	}
	if _, err := hex.DecodeString(rootHex); err != nil || len(rootHex) != 64 {
		panic("invalid sha256 hex root")
	}
	bKey := sensorID + "/" + caller.String() + "/" + strconv.FormatInt(fromHeight, 10) + "-" + strconv.FormatInt(toHeight, 10)
	batches.Set(bKey, &BatchRecord{
		SensorID:   sensorID,
		Witness:    caller,
		RootHex:    rootHex,
		Count:      count,
		FromHeight: fromHeight,
		ToHeight:   toHeight,
	})
}

// FeedSnapshot is a self-verifying summary of a sensor window for cross-realm consumers.
type FeedSnapshot struct {
	SensorID            string
	FromHeight          int64
	ToHeight            int64
	MinWitnesses        int
	ActiveWitnesses     int
	UnresolvedConflicts int
	MedianMilli         int64
	Samples             int
	Excursions          int64
	SnapshotDigest      [32]byte
	OK                  bool
}

// SensorQuorum returns the configured MinWitnesses quorum for a registered sensor.
func SensorQuorum(sensorID string) (int, bool) {
	rawS := sensors.Get(sensorID)
	if rawS == nil {
		return 0, false
	}
	return rawS.(*Sensor).MinWitnesses, true
}

// SensorMeta returns the metric and unit for a registered sensor.
func SensorMeta(sensorID string) (string, string, bool) {
	rawS := sensors.Get(sensorID)
	if rawS == nil {
		return "", "", false
	}
	s := rawS.(*Sensor)
	return s.Metric, s.Unit, true
}

// GetFeedSnapshot returns a full attested window snapshot including active quorum
// and unresolved conflict counts so downstream realms never blindly trust a scalar.
func GetFeedSnapshot(sensorID string, fromHeight int64, toHeight int64, minMilli int64, maxMilli int64) FeedSnapshot {
	snap := FeedSnapshot{
		SensorID:   sensorID,
		FromHeight: fromHeight,
		ToHeight:   toHeight,
	}
	if fromHeight <= 0 || toHeight < fromHeight || toHeight-fromHeight > MaxHeightWindow {
		return snap
	}
	rawS := sensors.Get(sensorID)
	rawList := sensorWitnesses.Get(sensorID)
	if rawS == nil || rawList == nil {
		return snap
	}
	s := rawS.(*Sensor)
	wAddrs := rawList.([]address)
	snap.MinWitnesses = s.MinWitnesses

	for _, wa := range wAddrs {
		rawW := witnesses.Get(witnessKey(sensorID, wa))
		if rawW != nil && !rawW.(*Witness).Slashed {
			snap.ActiveWitnesses++
		}
	}

	var series []int64
	for h := fromHeight; h <= toHeight; h++ {
		var vals []int64
		for _, wa := range wAddrs {
			slotKey := attest.Slot{
				SensorID: sensorID,
				Witness:  wa.String(),
				Height:   h,
			}.Key()
			if rawC := conflicts.Get(slotKey); rawC != nil {
				if !rawC.(*Conflict).Resolved {
					snap.UnresolvedConflicts++
				}
			}
			rawW := witnesses.Get(witnessKey(sensorID, wa))
			if rawW == nil || rawW.(*Witness).Slashed {
				continue
			}
			if rawR := readings.Get(slotKey); rawR != nil {
				vals = append(vals, rawR.(*storedReading).Reading.ValueMilli)
			}
		}
		if len(vals) >= s.MinWitnesses {
			if med, mOK := attest.MedianInt64(vals); mOK {
				series = append(series, med)
			}
		}
	}

	if len(series) > 0 {
		if overall, mOK := attest.MedianInt64(series); mOK {
			snap.MedianMilli = overall
			snap.Samples = len(series)
			snap.Excursions = attest.CountExcursions(series, minMilli, maxMilli)
			snap.OK = true
		}
	}

	payload := sensorID + ":" +
		strconv.FormatInt(fromHeight, 10) + ":" +
		strconv.FormatInt(toHeight, 10) + ":" +
		strconv.Itoa(snap.MinWitnesses) + ":" +
		strconv.Itoa(snap.ActiveWitnesses) + ":" +
		strconv.Itoa(snap.UnresolvedConflicts) + ":" +
		strconv.FormatInt(snap.MedianMilli, 10) + ":" +
		strconv.Itoa(snap.Samples) + ":" +
		strconv.FormatInt(snap.Excursions, 10)
	snap.SnapshotDigest = sha256.Sum256([]byte(payload))
	return snap
}

// Aggregate computes the per-height witness median, overall median, and
// excursion count over [fromHeight, toHeight] without floating-point math.
// Returns ok=false on invalid/unbounded windows or when no height meets quorum.
func Aggregate(sensorID string, fromHeight int64, toHeight int64, minMilli int64, maxMilli int64) (int64, int, int64, bool) {
	if fromHeight <= 0 || toHeight < fromHeight || toHeight-fromHeight > MaxHeightWindow {
		return 0, 0, 0, false
	}
	rawS := sensors.Get(sensorID)
	rawList := sensorWitnesses.Get(sensorID)
	if rawS == nil || rawList == nil {
		return 0, 0, 0, false
	}
	s := rawS.(*Sensor)
	wAddrs := rawList.([]address)

	var series []int64
	for h := fromHeight; h <= toHeight; h++ {
		var vals []int64
		for _, wa := range wAddrs {
			rawW := witnesses.Get(witnessKey(sensorID, wa))
			if rawW == nil || rawW.(*Witness).Slashed {
				continue
			}
			slotKey := attest.Slot{
				SensorID: sensorID,
				Witness:  wa.String(),
				Height:   h,
			}.Key()
			if rawR := readings.Get(slotKey); rawR != nil {
				vals = append(vals, rawR.(*storedReading).Reading.ValueMilli)
			}
		}
		if len(vals) >= s.MinWitnesses {
			med, mOK := attest.MedianInt64(vals)
			if mOK {
				series = append(series, med)
			}
		}
	}

	if len(series) == 0 {
		return 0, 0, 0, false
	}
	overall, ok := attest.MedianInt64(series)
	if !ok {
		return 0, 0, 0, false
	}
	excursions := attest.CountExcursions(series, minMilli, maxMilli)
	return overall, len(series), excursions, true
}

// Render serves a gnoweb Markdown dashboard with an inline SVG chart.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Groundtruth — Attested Real-World Measurements\n\n")
	sb.WriteString(ufmt.Sprintf("Block height: `%d` | Registered sensors: `%d`\n\n", runtime.ChainHeight(), sensors.Size()))

	if len(sensorOrder) == 0 {
		sb.WriteString("_No sensors registered yet._\n")
		return sb.String()
	}

	sb.WriteString("| Sensor | Metric | Unit | Last Height | Witnesses |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	limit := len(sensorOrder)
	if limit > MaxRenderRows {
		limit = MaxRenderRows
	}
	for i := 0; i < limit; i++ {
		id := sensorOrder[i]
		rawS := sensors.Get(id)
		s := rawS.(*Sensor)
		rawW := sensorWitnesses.Get(id)
		wCount := len(rawW.([]address))
		sb.WriteString(ufmt.Sprintf("| `%s` | %s | %s | %d | %d |\n", s.ID, s.Metric, s.Unit, s.LastHeight, wCount))
	}

	targetID := sensorOrder[0]
	if strings.HasPrefix(path, "sensor/") {
		candidate := strings.TrimPrefix(path, "sensor/")
		if sensors.Has(candidate) {
			targetID = candidate
		}
	}

	sb.WriteString("\n## Witness Status — `" + targetID + "`\n\n")
	if rawList := sensorWitnesses.Get(targetID); rawList != nil {
		for _, wa := range rawList.([]address) {
			if rawW := witnesses.Get(witnessKey(targetID, wa)); rawW != nil {
				w := rawW.(*Witness)
				status := "ACTIVE"
				if w.Slashed {
					status = "SLASHED"
				}
				sb.WriteString(ufmt.Sprintf("- `%s` — **%s** | Stake: `%d ugnot` | Accepted: `%d` | Conflicts: `%d`\n",
					w.Addr.String(), status, w.StakeUgnot, w.AcceptedCount, w.ConflictCount))
			}
		}
	}

	sb.WriteString("\n## Recent Attested Series\n\n")
	sb.WriteString(renderSeriesChart(targetID))
	sb.WriteString("\n")
	return sb.String()
}

func renderSeriesChart(sensorID string) string {
	rawS := sensors.Get(sensorID)
	if rawS == nil {
		return "_Unknown sensor._"
	}
	s := rawS.(*Sensor)
	if s.LastHeight <= 0 {
		return "_No readings recorded yet._"
	}
	from := s.LastHeight - 19
	if from < 1 {
		from = 1
	}

	rawList := sensorWitnesses.Get(sensorID)
	wAddrs := rawList.([]address)

	var heights []int64
	var pts []int64
	for h := from; h <= s.LastHeight; h++ {
		var vals []int64
		for _, wa := range wAddrs {
			rawW := witnesses.Get(witnessKey(sensorID, wa))
			if rawW == nil || rawW.(*Witness).Slashed {
				continue
			}
			key := attest.Slot{SensorID: sensorID, Witness: wa.String(), Height: h}.Key()
			if rawR := readings.Get(key); rawR != nil {
				vals = append(vals, rawR.(*storedReading).Reading.ValueMilli)
			}
		}
		if len(vals) >= s.MinWitnesses {
			if med, mOK := attest.MedianInt64(vals); mOK {
				heights = append(heights, h)
				pts = append(pts, med)
			}
		}
	}
	if len(pts) == 0 {
		return "_No active witness-quorum readings in recent window._"
	}

	blocks := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	var sb strings.Builder
	sb.WriteString("```text\n")
	for i, v := range pts {
		idx := int((v * 7) / 12000)
		if idx < 0 {
			idx = 0
		}
		if idx > 7 {
			idx = 7
		}
		flag := "OK"
		if v > 8000 || v < 2000 {
			flag = "EXCURSION"
		}
		sb.WriteString(ufmt.Sprintf("h=%d  %s  %d mC  [%s]\n", heights[i], blocks[idx], v, flag))
	}
	sb.WriteString("```")
	return sb.String()
}
