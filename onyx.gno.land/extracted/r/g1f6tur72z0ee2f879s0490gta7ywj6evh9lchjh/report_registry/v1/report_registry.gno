package report_registry

import "chain/runtime"

// Set this to the approved public signer address in the deployment artifact.
const deploymentPublisher = "g1f6tur72z0ee2f879s0490gta7ywj6evh9lchjh"

var (
	authorizedPublisher address
	reports             map[string]Report
)

type Report struct {
	ReportHash         string
	SourceHash         string
	AnalyzerVersion    string
	RiskClassification string
	Publisher          address
	PublishedAt        int64
}

func init() {
	authorizedPublisher = address(deploymentPublisher)
	if deploymentPublisher != "" && !authorizedPublisher.IsValid() {
		panic("invalid deployment publisher address")
	}
	reports = make(map[string]Report)
}

// Publish records a report keyed by reportHash. As a crossing function, cur is
// injected by the runtime. Only the configured direct user caller may write.
func Publish(cur realm, reportHash, sourceHash, analyzerVersion, risk string) string {
	caller := cur.Previous()
	if authorizedPublisher == address("") || !caller.IsUserCall() || caller.Address() != authorizedPublisher {
		panic("unauthorized publisher")
	}
	if !isCanonicalHash(reportHash) || !isCanonicalHash(sourceHash) {
		panic("invalid canonical hash")
	}
	if !isAnalyzerVersion(analyzerVersion) {
		panic("invalid analyzer version")
	}
	switch risk {
	case "CRITICAL", "HIGH", "MEDIUM", "LOW", "INFO":
	default:
		panic("invalid risk classification")
	}
	if _, exists := reports[reportHash]; exists {
		panic("report already published")
	}
	reports[reportHash] = Report{
		ReportHash:         reportHash,
		SourceHash:         sourceHash,
		AnalyzerVersion:    analyzerVersion,
		RiskClassification: risk,
		Publisher:          caller.Address(),
		PublishedAt:        runtime.ChainHeight(),
	}
	return reportHash
}

func GetReport(hash string) Report {
	return reports[hash]
}

func isCanonicalHash(hash string) bool {
	if len(hash) != 64 {
		return false
	}
	for i := 0; i < len(hash); i++ {
		c := hash[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// Analyzer releases use three decimal components without leading zeroes.
func isAnalyzerVersion(version string) bool {
	if len(version) < 5 || len(version) > 32 {
		return false
	}
	parts, digits := 1, 0
	leadingZero := false
	for i := 0; i < len(version); i++ {
		c := version[i]
		if c == '.' {
			if digits == 0 || parts == 3 {
				return false
			}
			parts++
			digits = 0
			continue
		}
		if c < '0' || c > '9' || (digits > 0 && leadingZero) {
			return false
		}
		if digits == 0 {
			leadingZero = c == '0'
		}
		digits++
	}
	return parts == 3 && digits > 0
}

func Render(path string) string {
	const header = "# RealmGuard Report Registry\n\n"
	if path == "" {
		return header + "Append a canonical report hash after ':' to look up one report.\n"
	}
	if !isCanonicalHash(path) {
		return header + "Invalid report hash.\n"
	}
	report, found := reports[path]
	if !found {
		return header + "Report not found.\n"
	}
	return header + "- " + path + " | risk=" + report.RiskClassification + " | publisher=" + report.Publisher.String() + "\n"
}
