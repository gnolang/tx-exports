package molt

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Banner is a gnoweb notice for the old version's page: who it is moving to,
// when, and what users can still do. noun names one record ("jar"). While
// the realm is live it only lists moves that were stopped, if any.
func (s *Source) Banner(noun string) string {
	h := runtime.ChainHeight()
	to := link(s.successor)
	switch s.state {
	case Live:
		return s.stopped()
	case Announced:
		var b strings.Builder
		b.WriteString("> [!WARNING]\n")
		b.WriteString("> **This realm is moving to " + to + ".**\n")
		if s.note != "" {
			b.WriteString(">\n> What changes: " + escape(s.note) + "\n")
		}
		b.WriteString(">\n> ")
		switch {
		case s.checkedInAt == 0:
			b.WriteString("The new version has not checked in yet. The notice period of " + i64(s.notice) +
				" blocks starts when it does. ")
		case h < s.ExportFrom():
			b.WriteString("The copy can start at block " + i64(s.ExportFrom()) + ", in " + i64(s.ExportFrom()-h) + " blocks. ")
		default:
			b.WriteString("The notice period is over, so anyone can start the copy from " + to + ". ")
		}
		b.WriteString("Until it does, everything works as usual, so you can leave if you disagree. ")
		b.WriteString("Read the new code first: [" + short(s.successor) + "$source](" + web(s.successor) + "$source).\n\n")
		return b.String()
	case Frozen:
		return "> [!CAUTION]\n" +
			"> **Moving to " + to + ": " + strconv.Itoa(s.cursor) + " of " + count(s.total, noun) + " copied.**\n" +
			"> Changes are paused while the copy runs. Your coins stay here until the new version passes its checks. " +
			"If it has not by block " + i64(s.ThawFrom()-1) + ", anyone can call `Thaw` to reopen this realm.\n\n"
	case Moved:
		return "> [!NOTE]\n" +
			"> **This realm moved to " + to + " at block " + i64(s.movedAt) + ". Use " + to + " from now on.**\n" +
			"> " + count(s.total, noun) + " and " + gnot(s.coins) + " moved. The new version checked them against this one " +
			"before it opened (digest `" + short(hexOf(s.digest)) + "`). This page is read-only.\n\n"
	}
	return ""
}

// stopped names the successors whose move was stopped. They can never be
// announced again.
func (s *Source) stopped() string {
	if len(s.burned) == 0 {
		return ""
	}
	links := make([]string, len(s.burned))
	for i, p := range s.burned {
		links[i] = link(p)
	}
	return "> [!NOTE]\n> **Stopped moves:** " + strings.Join(links, ", ") +
		". A realm whose move was stopped can never take over this one.\n\n"
}

// Banner is a gnoweb notice for the new version's page: where its state came
// from and whether the chain has checked it. noun names one record ("jar").
func (k *Sink) Banner(noun string) string {
	from := link(k.predecessor)
	switch k.state {
	case Pending:
		return "> [!NOTE]\n> **Not open yet.** This version takes over the " + noun + "s and coins of " + from +
			" once the move from it is done. Until then it accepts no changes.\n\n"
	case Importing:
		return "> [!NOTE]\n> **Moving in from " + from + ": " + count(k.count, noun) +
			" stored so far.** It opens when `Finish` checks the copy against the old version.\n\n"
	}
	return "> [!TIP]\n> **Moved from " + from + " at block " + i64(k.openedAt) + ".** " +
		count(k.count, noun) + " and " + gnot(k.coins) + " came over. " +
		"The count, the digest `" + short(hexOf(k.digest)) + "` and the coins matched the old version, so this version opened.\n\n"
}

func link(path string) string {
	return "[" + short(path) + "](" + web(path) + ")"
}

// web turns a package path into a gnoweb link.
func web(path string) string {
	return strings.TrimPrefix(path, "gno.land")
}

// short keeps a path or digest readable: long address namespaces and
// digests are cut in the middle.
func short(s string) string {
	parts := strings.Split(s, "/")
	for i, p := range parts {
		if len(p) > 20 {
			parts[i] = p[:6] + "…" + p[len(p)-4:]
		}
	}
	return strings.Join(parts, "/")
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return i64(whole) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return i64(whole) + "." + strings.TrimRight(f, "0") + " GNOT"
}

func escape(s string) string {
	return strings.NewReplacer("\\", "\\\\", "\n", " ", "<", "&lt;", ">", "&gt;", "[", "\\[", "]", "\\]").Replace(s)
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// count writes "1 record" or "3 records".
func count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}
