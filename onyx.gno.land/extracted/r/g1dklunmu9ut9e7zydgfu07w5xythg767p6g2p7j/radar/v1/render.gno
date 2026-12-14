package radar

import (
	"chain/runtime"
	"strconv"
	"strings"

	pradar "gno.land/p/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1"
)

const renderBasePath = "/r/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1"

// Render returns gnoweb-ready Markdown for "", "page/<n>", "w/<id>", "criteria", and "verify".
func Render(path string) string {
	trimmed := strings.Trim(path, "/")
	if trimmed == "" {
		return renderIndex(1)
	}
	if trimmed == "criteria" {
		return renderCriteria()
	}
	if trimmed == "verify" {
		return renderVerify()
	}
	if strings.HasPrefix(trimmed, "page/") {
		n, err := strconv.Atoi(trimmed[len("page/"):])
		if err != nil || n < 1 {
			return "# Page not found\n\nUse a positive page number, for example `page/1`.\n"
		}
		return renderIndex(n)
	}
	if strings.HasPrefix(trimmed, "w/") {
		id, err := strconv.Atoi(trimmed[len("w/"):])
		if err != nil || id < 1 {
			return "# Realm not found\n\nWatch IDs are positive integers, for example `w/1`.\n"
		}
		return renderDetail(id)
	}
	return "# Page not found\n\nReturn to [Retention Radar](" + renderBasePath + ").\n"
}

func renderIndex(page int) string {
	var b strings.Builder
	total := watchesByPath.Size()
	totalPages := (total + PageSize - 1) / PageSize
	if totalPages < 1 {
		totalPages = 1
	}

	b.WriteString("# Retention Radar\n\n")
	b.WriteString("Paste any Gno realm and see, in plain numbers, how close it is to the Builder Retention Prize thresholds, counted the official way, with every number verifiable.\n\n")
	b.WriteString("Network: `" + runtime.ChainID() + "` | Watched realms: " + strconv.Itoa(total) + " | ")
	b.WriteString("[Criteria](" + renderBasePath + ":criteria) | [Verify](" + renderBasePath + ":verify)\n\n")

	if total == 0 {
		b.WriteString("No realms watched yet. Call `Watch` with a realm path to start.\n\n")
		b.WriteString("---\n\nNot affiliated with Gno.land. Numbers come from public indexer data. Verify them yourself.\n")
		return b.String()
	}

	offset := (page - 1) * PageSize
	if offset >= total {
		b.WriteString("No entries on page " + strconv.Itoa(page) + ". Return to [page 1](" + renderBasePath + ").\n")
		return b.String()
	}

	b.WriteString("| Realm | Users | Direct txs | Active (30 days) | Nearest checkpoint | Status |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")

	watchesByID.IterateByOffset(offset, PageSize, func(_ string, value any) bool {
		w := value.(*WatchEntry)
		users, txs, mau, hasSnap := latestMetrics(w)
		checkpoint, pct, status := statusSummary(users, txs, mau, hasSnap)

		t, _ := pradar.ThresholdsFor(checkpoint)
		b.WriteString("| [" + w.Path + "](" + renderBasePath + ":w/" + strconv.Itoa(w.ID) + ") | ")
		b.WriteString(strconv.Itoa(users) + " / " + strconv.Itoa(t.Users) + " | ")
		b.WriteString(strconv.Itoa(txs) + " / " + strconv.Itoa(t.DirectTxs) + " | ")
		b.WriteString(strconv.Itoa(mau) + " / " + strconv.Itoa(t.MAU) + " | ")
		b.WriteString("M" + strconv.Itoa(checkpoint) + " `" + pradar.Bar(pct, 10) + "` " + strconv.Itoa(pct) + "% | ")
		b.WriteString(status + " |\n")
		return false
	})

	b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(totalPages))
	if page > 1 {
		b.WriteString(" | [Previous](" + renderBasePath + ":page/" + strconv.Itoa(page-1) + ")")
	}
	if page < totalPages {
		b.WriteString(" | [Next](" + renderBasePath + ":page/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n\n---\n\nNot affiliated with Gno.land. Numbers come from public indexer data. Verify them yourself.\n")
	return b.String()
}

func renderDetail(id int) string {
	w := getWatchByID(id)
	if w == nil {
		return "# Realm not found\n\nNo watched realm with ID `" + strconv.Itoa(id) + "`. Return to [Retention Radar](" + renderBasePath + ").\n"
	}

	var b strings.Builder
	users, txs, mau, hasSnap := latestMetrics(w)
	mc := getMonthCounts(w, currentUTCMonth())
	t3, _ := pradar.ThresholdsFor(3)
	t6, _ := pradar.ThresholdsFor(6)

	b.WriteString("# " + w.Path + "\n\n")
	b.WriteString("[Back to ledger](" + renderBasePath + ") | [Criteria](" + renderBasePath + ":criteria) | [Verify](" + renderBasePath + ":verify)\n\n")

	b.WriteString("## On-chain metrics\n\n")
	if !hasSnap {
		b.WriteString("No daily snapshot has been posted yet.\n\n")
	} else {
		b.WriteString("Latest snapshot day (UTC): `" + strconv.FormatInt(w.LastDay, 10) + "`\n\n")
	}

	b.WriteString("| Metric | Current | Month 3 | Month 6 | Month 3 progress |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	b.WriteString("| Unique addresses | " + strconv.Itoa(users) + " | " + strconv.Itoa(t3.Users) + " | " + strconv.Itoa(t6.Users) + " | `" + pradar.Bar(pradar.Percent(users, t3.Users), 10) + "` " + strconv.Itoa(pradar.Percent(users, t3.Users)) + "% |\n")
	b.WriteString("| Direct transactions | " + strconv.Itoa(txs) + " | " + strconv.Itoa(t3.DirectTxs) + " | " + strconv.Itoa(t6.DirectTxs) + " | `" + pradar.Bar(pradar.Percent(txs, t3.DirectTxs), 10) + "` " + strconv.Itoa(pradar.Percent(txs, t3.DirectTxs)) + "% |\n")
	b.WriteString("| Monthly active addresses | " + strconv.Itoa(mau) + " | " + strconv.Itoa(t3.MAU) + " | " + strconv.Itoa(t6.MAU) + " | `" + pradar.Bar(pradar.Percent(mau, t3.MAU), 10) + "` " + strconv.Itoa(pradar.Percent(mau, t3.MAU)) + "% |\n\n")

	b.WriteString("## Reported activity (self-reported, not verified)\n\n")
	b.WriteString("Current month (`" + currentUTCMonth() + "`):\n\n")
	b.WriteString("- Releases (reported): " + strconv.Itoa(mc.Releases) + " / " + strconv.Itoa(t3.ReleasesPerMonth) + "\n")
	b.WriteString("- Public updates (reported): " + strconv.Itoa(mc.Updates) + " / " + strconv.Itoa(t3.UpdatesPerMonth) + "\n\n")

	b.WriteString("## Recent snapshots (last " + strconv.Itoa(MaxRenderSnaps) + ")\n\n")
	if w.Snaps.Size() == 0 {
		b.WriteString("No snapshots stored yet.\n\n")
	} else {
		b.WriteString("| UTC day | Users | Direct txs | MAU | Hash |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		w.Snaps.ReverseIterateByOffset(0, MaxRenderSnaps, func(_ string, value any) bool {
			ss := value.(*StoredSnapshot)
			b.WriteString("| " + strconv.FormatInt(ss.Snap.Day, 10) + " | ")
			b.WriteString(strconv.Itoa(ss.Snap.Users) + " | ")
			b.WriteString(strconv.Itoa(ss.Snap.DirectTxs) + " | ")
			b.WriteString(strconv.Itoa(ss.Snap.MAU) + " | ")
			b.WriteString("`" + ss.Hash + "` |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## README badge\n\n")
	b.WriteString("```markdown\n")
	b.WriteString("![Retention](https://<your-domain>/api/badge?realm=" + urlEncodePath(w.Path) + "&metric=status&checkpoint=3)\n")
	b.WriteString("```\n\n")

	b.WriteString("---\n\nNot affiliated with Gno.land. Numbers come from public indexer data. Verify them yourself.\n")
	return b.String()
}

func renderCriteria() string {
	var b strings.Builder
	b.WriteString("# Official criteria and counting rules\n\n")
	b.WriteString("[Back to ledger](" + renderBasePath + ") | [Verify](" + renderBasePath + ":verify)\n\n")

	b.WriteString("## Official Builder Retention Prize thresholds\n\n")
	b.WriteString("| Criterion | Month 3 | Month 6 |\n")
	b.WriteString("| --- | --- | --- |\n")
	b.WriteString("| Unique addresses | 50 | 100 |\n")
	b.WriteString("| Direct transactions calling the realm (cross-realm calls excluded) | 500 | 1,500 |\n")
	b.WriteString("| Monthly active addresses | 20 | 50 |\n")
	b.WriteString("| Releases or mainnet deployments per month (reported) | 1 | 1 |\n")
	b.WriteString("| Public project updates per month (reported) | 2 | 2 |\n")
	b.WriteString("| Live on mainnet at checkpoint | Yes | Yes |\n\n")

	b.WriteString("## Counting assumptions\n\n")
	b.WriteString("- **Direct transaction:** a successful `MsgCall` whose `pkg_path` equals the watched realm path. Failed transactions and `MsgRun` scripts are excluded.\n")
	b.WriteString("- **Unique addresses:** distinct `caller` addresses across all qualifying direct transactions up to and including the snapshot UTC day.\n")
	b.WriteString("- **Monthly active addresses:** distinct `caller` addresses with at least one qualifying direct transaction in the rolling 30-day window `[D-29, D]`.\n")
	b.WriteString("- **UTC day:** `floor(block_unix_time / 86400)`.\n")
	b.WriteString("- **Releases and updates:** self-reported via `LogUpdate` and always labelled reported, never verified.\n\n")

	b.WriteString("---\n\nNot affiliated with Gno.land. Numbers come from public indexer data. Verify them yourself.\n")
	return b.String()
}

func renderVerify() string {
	var b strings.Builder
	b.WriteString("# Verify these numbers\n\n")
	b.WriteString("[Back to ledger](" + renderBasePath + ") | [Criteria](" + renderBasePath + ":criteria)\n\n")
	b.WriteString("Every snapshot stored in this realm is hash-chained on-chain using SHA-256 over:\n\n")
	b.WriteString("```\nradar/v1|<path>|<day>|<users>|<directTxs>|<mau>|<prevHash>\n```\n\n")
	b.WriteString("You do not need to trust the keeper. Recompute every number and hash from the public indexer with Python (standard library only):\n\n")
	b.WriteString("```bash\n")
	b.WriteString("python3 verifier/verify.py \\\n")
	b.WriteString("  --radar gno.land/r/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1 \\\n")
	b.WriteString("  --path gno.land/r/<namespace>/<realm>\n")
	b.WriteString("```\n\n")
	b.WriteString("Or verify every watched realm:\n\n")
	b.WriteString("```bash\n")
	b.WriteString("python3 verifier/verify.py \\\n")
	b.WriteString("  --radar gno.land/r/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1 \\\n")
	b.WriteString("  --all\n")
	b.WriteString("```\n\n")
	b.WriteString("The script exits `0` and prints `ALL MATCH` only if every snapshot's numbers and hash chain match.\n\n")
	b.WriteString("---\n\nNot affiliated with Gno.land. Numbers come from public indexer data. Verify them yourself.\n")
	return b.String()
}

func latestMetrics(w *WatchEntry) (users, txs, mau int, hasSnap bool) {
	if w.LastDay < 0 {
		return 0, 0, 0, false
	}
	v := w.Snaps.Get(padDay(w.LastDay))
	if v == nil {
		return 0, 0, 0, false
	}
	ss := v.(*StoredSnapshot)
	return ss.Snap.Users, ss.Snap.DirectTxs, ss.Snap.MAU, true
}

func statusSummary(users, txs, mau int, hasSnap bool) (checkpoint int, avgPct int, status string) {
	t3, _ := pradar.ThresholdsFor(3)
	t6, _ := pradar.ThresholdsFor(6)

	m3Done := users >= t3.Users && txs >= t3.DirectTxs && mau >= t3.MAU
	if m3Done {
		p6 := (pradar.Percent(users, t6.Users) + pradar.Percent(txs, t6.DirectTxs) + pradar.Percent(mau, t6.MAU)) / 3
		if users >= t6.Users && txs >= t6.DirectTxs && mau >= t6.MAU {
			return 6, 100, "Month 6 reached"
		}
		return 6, p6, "Month 3 reached"
	}

	p3 := (pradar.Percent(users, t3.Users) + pradar.Percent(txs, t3.DirectTxs) + pradar.Percent(mau, t3.MAU)) / 3
	if !hasSnap || (users == 0 && txs == 0 && mau == 0) {
		return 3, 0, "No activity yet"
	}
	if p3 >= 50 {
		return 3, p3, "Halfway to month 3"
	}
	return 3, p3, "Just started"
}

func urlEncodePath(path string) string {
	return strings.ReplaceAll(path, "/", "%2F")
}
