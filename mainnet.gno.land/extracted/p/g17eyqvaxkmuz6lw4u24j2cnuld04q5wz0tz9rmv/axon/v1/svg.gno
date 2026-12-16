package axon

import "strconv"

// ControlSVG renders the v1 multi-panel status card for the realm's
// Render() home page: header with the BalanceInvariant badge, four KPI
// cards (jobs, topics/subscriptions, escrowed ugnot, dead letters) and
// an execution-timeline sparkline (last <= 20 executions, green =
// success, red = failure). All interpolated values are integers or
// booleans, so the output needs no escaping. Canvas: 720x200.
func ControlSVG(jobs, due, topics, activeSubs, quarantined, dlq int, escrowUgnot int64, invariantKnown, invariantOK bool, history []bool) string {
	card := func(x int, label, value, sub string) string {
		return "<rect x=\"" + strconv.Itoa(x) + "\" y=\"48\" width=\"168\" height=\"64\" fill=\"#161b22\" stroke=\"#30363d\" rx=\"6\"/>" +
			"<text x=\"" + strconv.Itoa(x+12) + "\" y=\"68\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"9\">" + label + "</text>" +
			"<text x=\"" + strconv.Itoa(x+12) + "\" y=\"92\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"17\">" + value + "</text>" +
			"<text x=\"" + strconv.Itoa(x+12) + "\" y=\"106\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"9\">" + sub + "</text>"
	}

	badgeColor, badgeText := "#6e7681", "invariant: unchecked"
	if invariantKnown && invariantOK {
		badgeColor, badgeText = "#238636", "invariant: OK"
	} else if invariantKnown {
		badgeColor, badgeText = "#da3633", "invariant: FAIL"
	}

	s := "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"720\" height=\"200\" viewBox=\"0 0 720 200\">" +
		"<rect width=\"720\" height=\"200\" fill=\"#0d1117\" rx=\"10\"/>" +
		"<text x=\"16\" y=\"30\" fill=\"#e6edf3\" font-family=\"monospace\" font-size=\"15\">axon v1 — keeper + event bus</text>" +
		"<rect x=\"540\" y=\"14\" width=\"164\" height=\"22\" fill=\"" + badgeColor + "\" rx=\"11\"/>" +
		"<text x=\"622\" y=\"29\" fill=\"#ffffff\" font-family=\"monospace\" font-size=\"10\" text-anchor=\"middle\">" + badgeText + "</text>"

	s += card(12, "JOBS", strconv.Itoa(jobs), strconv.Itoa(due)+" due &amp; funded")
	s += card(188, "TOPICS", strconv.Itoa(topics), strconv.Itoa(activeSubs)+" active \u00b7 "+strconv.Itoa(quarantined)+" quarantined")
	s += card(364, "ESCROWED UGNOT", strconv.FormatInt(escrowUgnot, 10), "jobs + subs + pending")
	s += card(540, "DEAD LETTERS", strconv.Itoa(dlq), "queue in page :dlq")

	// Execution timeline sparkline: baseline y=178, bars 30px tall.
	s += "<text x=\"12\" y=\"140\" fill=\"#9fb0c3\" font-family=\"monospace\" font-size=\"9\">EXECUTION TIMELINE (LAST " +
		strconv.Itoa(len(history)) + ")</text>"
	s += "<line x1=\"12\" y1=\"178\" x2=\"708\" y2=\"178\" stroke=\"#30363d\" stroke-width=\"1\"/>"
	if len(history) == 0 {
		s += "<text x=\"12\" y=\"170\" fill=\"#6e7681\" font-family=\"monospace\" font-size=\"10\">no executions yet</text>"
	}
	for i, ok := range history {
		if i >= 20 {
			break
		}
		color := "#3fb950"
		if !ok {
			color = "#f85149"
		}
		x := 12 + i*34
		s += "<rect x=\"" + strconv.Itoa(x) + "\" y=\"148\" width=\"22\" height=\"30\" fill=\"" + color + "\" rx=\"2\"/>"
	}
	s += "</svg>"
	return s
}
