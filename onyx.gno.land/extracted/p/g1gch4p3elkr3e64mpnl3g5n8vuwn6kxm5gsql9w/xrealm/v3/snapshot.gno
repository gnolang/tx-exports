package xrealm

import "strings"

const maxSnapshotMetrics = 64

const maxMetricKeyLength = 64

func (snapshot Snapshot) Validate() Outcome {
	if snapshot.Version.IsZero() {
		return Failed(ErrSnapshotInvalid, "snapshot", "version must not be zero")
	}
	if !validVersion(snapshot.Version) {
		return Failed(ErrSnapshotInvalid, "snapshot", "version components must not be negative")
	}
	if len(snapshot.Metrics) > maxSnapshotMetrics {
		return Failed(ErrSnapshotInvalid, "snapshot", "metric limit reached")
	}
	seen := []string{}
	for _, metric := range snapshot.Metrics {
		if metric.Key == "" {
			return Failed(ErrSnapshotInvalid, "snapshot", "metric key must not be empty")
		}
		if len(metric.Key) > maxMetricKeyLength {
			return Failed(ErrSnapshotInvalid, metric.Key, "metric key limit reached")
		}
		if containsMetric(seen, metric.Key) {
			return Failed(ErrSnapshotInvalid, metric.Key, "duplicate metric key")
		}
		seen = append(seen, metric.Key)
	}
	return Passed()
}

func (snapshot Snapshot) Clone() Snapshot {
	clone := snapshot
	clone.Metrics = append([]Metric{}, snapshot.Metrics...)
	return clone
}

func (snapshot Snapshot) Value(key string) (int64, bool) {
	for _, metric := range snapshot.Metrics {
		if metric.Key == key {
			return metric.Value, true
		}
	}
	return 0, false
}

func (snapshot Snapshot) Has(key string) bool {
	_, ok := snapshot.Value(key)
	return ok
}

func CheckSnapshotVersion(snapshot Snapshot, version Version) Outcome {
	if !validVersion(snapshot.Version) {
		return Failed(ErrSnapshotInvalid, "snapshot", "snapshot version components must not be negative")
	}
	if snapshot.Version.Compare(version) != 0 {
		return Failed(ErrVersionIncompatible, "snapshot", "snapshot declares "+snapshot.Version.String()+", registry declares "+version.String())
	}
	return Passed()
}

func SnapshotHash(snapshot Snapshot) Hash {
	requireValidSnapshot(snapshot)
	builder := []string{"xrealm.snapshot.v1", snapshot.Version.String()}
	for _, metric := range sortedMetrics(snapshot.Metrics) {
		builder = append(builder, encodeField(metric.Key)+":"+int64Text(metric.Value))
	}
	return hashText(strings.Join(builder, "|"))
}

func requireValidSnapshot(snapshot Snapshot) {
	if outcome := snapshot.Validate(); !outcome.IsOK() {
		panic(outcome.Failure)
	}
}

func containsMetric(values []string, target string) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}

func sortedMetrics(metrics []Metric) []Metric {
	sorted := append([]Metric{}, metrics...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].Key < sorted[j-1].Key; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}
