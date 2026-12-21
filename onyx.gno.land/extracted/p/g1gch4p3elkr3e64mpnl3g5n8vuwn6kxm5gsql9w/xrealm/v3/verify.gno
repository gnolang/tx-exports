package xrealm

const maxVerifyDeltas = maxSnapshotMetrics * 2

const maxInt64Value int64 = 9223372036854775807

const minInt64Value int64 = -9223372036854775807 - 1

func Diff(before Snapshot, after Snapshot) ([]Delta, Outcome) {
	if outcome := before.Validate(); !outcome.IsOK() {
		return nil, outcome
	}
	if outcome := after.Validate(); !outcome.IsOK() {
		return nil, outcome
	}
	if len(before.Metrics) == 0 || len(after.Metrics) == 0 {
		return nil, Failed(ErrSnapshotInvalid, "snapshot", "empty snapshot can not prove a composition")
	}
	if before.Version.Compare(after.Version) != 0 {
		return nil, Failed(ErrSnapshotInvalid, "snapshot", "version changed during composition")
	}
	keys := unionKeys(before, after)
	deltas := []Delta{}
	for _, key := range keys {
		previous, previousFound := before.Value(key)
		current, currentFound := after.Value(key)
		if previous == current && previousFound == currentFound {
			continue
		}
		value, ok := deltaValue(previous, current)
		if !ok {
			return nil, Failed(ErrSnapshotInvalid, key, "delta overflows int64")
		}
		deltas = append(deltas, Delta{Key: key, Value: value})
	}
	return deltas, Passed()
}

func Verify(before Snapshot, after Snapshot, expected []Delta) Outcome {
	if len(expected) == 0 {
		return Failed(ErrPostconditionFailed, "delta", "expected deltas must not be empty")
	}
	actual, outcome := Diff(before, after)
	if !outcome.IsOK() {
		return outcome
	}
	if outcome := validateDeltas(expected); !outcome.IsOK() {
		return outcome
	}
	sortedActual := sortedDeltas(actual)
	sortedExpected := sortedDeltas(expected)
	if len(sortedActual) != len(sortedExpected) {
		return Failed(ErrPostconditionFailed, "delta", "expected "+intText(len(sortedExpected))+" changes, got "+intText(len(sortedActual)))
	}
	for index := range sortedExpected {
		if sortedActual[index].Key != sortedExpected[index].Key {
			return Failed(ErrPostconditionFailed, sortedActual[index].Key, "unexpected change of "+sortedActual[index].Key)
		}
		if sortedActual[index].Value != sortedExpected[index].Value {
			return Failed(ErrPostconditionFailed, sortedExpected[index].Key, "expected "+int64Text(sortedExpected[index].Value)+", got "+int64Text(sortedActual[index].Value))
		}
	}
	return Passed()
}

func validateDeltas(deltas []Delta) Outcome {
	if len(deltas) > maxVerifyDeltas {
		return Failed(ErrPostconditionFailed, "delta", "expected delta limit reached")
	}
	seen := []string{}
	for _, delta := range deltas {
		if delta.Key == "" {
			return Failed(ErrPostconditionFailed, "delta", "delta key must not be empty")
		}
		if containsMetric(seen, delta.Key) {
			return Failed(ErrPostconditionFailed, delta.Key, "duplicate expected delta")
		}
		seen = append(seen, delta.Key)
	}
	return Passed()
}

func unionKeys(before Snapshot, after Snapshot) []string {
	keys := []string{}
	for _, metric := range before.Metrics {
		keys = append(keys, metric.Key)
	}
	for _, metric := range after.Metrics {
		if !containsMetric(keys, metric.Key) {
			keys = append(keys, metric.Key)
		}
	}
	return sortedTexts(keys)
}

func sortedDeltas(deltas []Delta) []Delta {
	sorted := append([]Delta{}, deltas...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].Key < sorted[j-1].Key; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}

func sortedTexts(values []string) []string {
	sorted := append([]string{}, values...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j] < sorted[j-1]; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}

func intText(value int) string {
	return int64Text(int64(value))
}

func deltaValue(previous int64, current int64) (int64, bool) {
	if previous > 0 && current < minInt64Value+previous {
		return 0, false
	}
	if previous < 0 && current > maxInt64Value+previous {
		return 0, false
	}
	return current - previous, true
}
