package axon

import "strconv"

// SummarySVG renders a small deterministic status card for the realm's
// Render() home page. All interpolated values are integers, so the
// output needs no escaping.
func SummarySVG(jobs, ready, topics, subs, dlqLen int) string {
	bar := func(y, val, max int, color string) string {
		w := 0
		if max > 0 {
			w = val * 180 / max
			if val > 0 && w == 0 {
				w = 2
			}
			if w > 180 {
				w = 180 // never draw past the 320px canvas
			}
		}
		return "<rect x=\"110\" y=\"" + strconv.Itoa(y) + "\" width=\"" + strconv.Itoa(w) +
			"\" height=\"10\" fill=\"" + color + "\" rx=\"2\"/>"
	}
	maxJobs := jobs
	if ready > maxJobs {
		maxJobs = ready
	}
	if maxJobs == 0 {
		maxJobs = 1
	}
	return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"320\" height=\"118\" viewBox=\"0 0 320 118\">" +
		"<rect width=\"320\" height=\"118\" fill=\"#0d1117\" rx=\"8\"/>" +
		"<text x=\"12\" y=\"20\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"12\">axon keeper + bus</text>" +
		"<text x=\"12\" y=\"44\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"10\">jobs</text>" +
		bar(36, jobs, maxJobs, "#3fb950") +
		"<text x=\"12\" y=\"64\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"10\">due</text>" +
		bar(56, ready, maxJobs, "#d29922") +
		"<text x=\"12\" y=\"84\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"10\">topics</text>" +
		bar(76, topics, 32, "#58a6ff") +
		"<text x=\"12\" y=\"104\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"10\">dlq</text>" +
		bar(96, dlqLen, DLQCapacity, "#f85149") +
		"<text x=\"298\" y=\"44\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"10\" text-anchor=\"end\">" + strconv.Itoa(jobs) + "</text>" +
		"<text x=\"298\" y=\"64\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"10\" text-anchor=\"end\">" + strconv.Itoa(ready) + "</text>" +
		"<text x=\"298\" y=\"84\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"10\" text-anchor=\"end\">" + strconv.Itoa(topics) + "/" + strconv.Itoa(subs) + "</text>" +
		"<text x=\"298\" y=\"104\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"10\" text-anchor=\"end\">" + strconv.Itoa(dlqLen) + "</text>" +
		"</svg>"
}
