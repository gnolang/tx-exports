package countersign

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1shnjmflklgrvzdajccprv4cxd2zhxk79hlvk3n/cosign"
)

const (
	self      = "countersign" // relative link base for gnoweb
	homeLimit = 10
	addrLimit = 50
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("doc/{id}", renderDoc)
	router.HandleFunc("hash/{digest}", renderHash)
	router.HandleFunc("addr/{addr}", renderAddr)
	router.NotFoundHandler = func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not found\n\nNo page at `" + sanitize.InlineText(req.Path) + "`. [Back to Countersign](" + self + ")\n")
	}
}

// Render serves the gnoweb pages:
//
//	""               overview, latest documents, how to use
//	"doc/<id>"       the certificate page of one document
//	"hash/<sha256>"  verify a file by its fingerprint
//	"addr/<g1...>"   documents an address owns or must sign
func Render(path string) string {
	return router.Render(path)
}

func fmtTime(t time.Time) string {
	if t.IsZero() {
		return "—"
	}
	return t.UTC().Format("2006-01-02 15:04 UTC")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func addrLink(a address) string {
	return "[" + shortAddr(a) + "](" + self + ":addr/" + a.String() + ")"
}

func docLink(d *cosign.Document) string {
	return "[" + sanitize.InlineText(d.Title) + "](" + self + ":doc/" + strconv.Itoa(d.ID) + ")"
}

func docRow(d *cosign.Document, now time.Time) string {
	return ufmt.Sprintf("| %d | %s | %s | %d / %d | %s |\n",
		d.ID, "["+sanitize.TableCell(d.Title)+"]("+self+":doc/"+strconv.Itoa(d.ID)+")",
		d.StatusAt(now).Badge(), d.SignedCount(), len(d.Answers), fmtTime(d.CreatedAt))
}

const tableHead = "| # | Document | Status | Signed | Registered |\n| ---: | --- | --- | :---: | --- |\n"

func plural(n int, word string) string {
	s := "**" + strconv.Itoa(n) + "** " + word
	if n != 1 && !strings.HasPrefix(word, "fully") {
		s += "s"
	}
	return s
}

func stats(now time.Time) (complete, signatures int) {
	docs.Iterate("", "", func(_ string, v any) bool {
		d := v.(*cosign.Document)
		if d.StatusAt(now) == cosign.Complete {
			complete++
		}
		signatures += d.SignedCount()
		return false
	})
	return
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	now := time.Now()
	complete, sigs := stats(now)
	var b strings.Builder
	b.WriteString("# ✍️ Countersign\n\n")
	b.WriteString("**Multi-party signing for any file, recorded on Gno.land.**\n\n")
	b.WriteString("Pin a file's SHA-256 fingerprint, name who must sign, and share one link. ")
	b.WriteString("Each signer hashes their own copy and signs with that hash, so every signature points at the exact same bytes. ")
	b.WriteString("Anyone can check a file later by its fingerprint, with no wallet and no account.\n\n")
	b.WriteString("> " + plural(lastID, "document") + " · " + plural(complete, "fully signed") + " · " + plural(sigs, "signature") + "\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Hash your file** on your own machine: `sha256sum agreement.pdf`\n")
	b.WriteString("2. **Register it** with a title and the signers' addresses: [Register](" + self + "$help&func=Register)\n")
	b.WriteString("3. **Signers sign** with the hash of *their* copy. A different file gives a different hash and the signature is refused: [Sign](" + self + "$help&func=Sign)\n")
	b.WriteString("4. **Anyone verifies** a file at `" + self + ":hash/SHA256`\n\n")
	b.WriteString("Signers can also [Decline](" + self + "$help&func=Decline) with a reason. The owner can [Revoke](" + self + "$help&func=Revoke) a document or [hand it over](" + self + "$help&func=TransferOwnership). Nothing is ever deleted: every step stays in the document's history.\n\n")

	b.WriteString("## Latest documents\n\n")
	if lastID == 0 {
		b.WriteString("_No documents yet._\n\n")
	} else {
		b.WriteString(tableHead)
		docs.ReverseIterateByOffset(0, homeLimit, func(_ string, v any) bool {
			b.WriteString(docRow(v.(*cosign.Document), now))
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Look something up\n\n")
	b.WriteString("- A file: `" + self + ":hash/SHA256` (the SHA-256 of the file)\n")
	b.WriteString("- An address (documents it owns or must sign): `" + self + ":addr/ADDRESS` (a g1 address)\n")
	b.WriteString("- A document: `" + self + ":doc/NUMBER`\n\n")
	b.WriteString("---\n\nBuilt by Berry Creative LLC. Status labels: 🟡 collecting · 🟢 fully signed · 🔴 declined · ⚪ expired · ⛔ revoked\n")
	res.Write(b.String())
}

func renderDoc(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil || id < 1 || id > lastID {
		res.Write("# Document not found\n\nThere is no document with that number. [Back to Countersign](" + self + ")\n")
		return
	}
	d := docs.Get(idKey(id)).(*cosign.Document)
	now := time.Now()
	st := d.StatusAt(now)
	sid := strconv.Itoa(id)

	var b strings.Builder
	b.WriteString("# 📄 " + sanitize.InlineText(d.Title) + "\n\n")
	b.WriteString(ufmt.Sprintf("**%s** · %d of %d signatures · document #%d\n\n", st.Badge(), d.SignedCount(), len(d.Answers), d.ID))
	if d.Note != "" {
		b.WriteString("> " + sanitize.InlineText(d.Note) + "\n\n")
	}
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| SHA-256 | `" + d.Digest + "` |\n")
	b.WriteString("| Owner | " + addrLink(d.Owner) + " |\n")
	if d.Creator != d.Owner {
		b.WriteString("| Registered by | " + addrLink(d.Creator) + " |\n")
	}
	b.WriteString(ufmt.Sprintf("| Registered | %s (block %d) |\n", fmtTime(d.CreatedAt), d.Height))
	if d.Deadline.IsZero() {
		b.WriteString("| Signing deadline | none |\n")
	} else {
		b.WriteString("| Signing deadline | " + fmtTime(d.Deadline) + " |\n")
	}
	if st == cosign.Complete {
		b.WriteString("| Fully signed | " + fmtTime(d.CompletedAt()) + " |\n")
	}
	if d.Revoked {
		reason := d.Reason
		if reason == "" {
			reason = "no reason given"
		}
		b.WriteString("| Revoked | " + sanitize.TableCell(reason) + " |\n")
	}
	b.WriteString("\n## Signers\n\n| Signer | Answer | When | Block |\n| --- | --- | --- | ---: |\n")
	for _, a := range d.Answers {
		answer, when, height := "⏳ waiting", "—", "—"
		if a.Signed {
			answer = "✅ signed"
		} else if a.Declined {
			answer = "❌ declined"
			if a.Reason != "" {
				answer += ": " + sanitize.TableCell(a.Reason)
			}
		}
		if a.Answered() {
			when = fmtTime(a.At)
			height = strconv.Itoa(int(a.Height))
		}
		b.WriteString("| " + addrLink(a.Signer) + " | " + answer + " | " + when + " | " + height + " |\n")
	}

	b.WriteString("\n## Check your copy\n\n")
	b.WriteString("Run `sha256sum agreement.pdf` (macOS: `shasum -a 256 agreement.pdf`). If the result equals the SHA-256 above, your file is the one on this page. ")
	b.WriteString("[All documents with this fingerprint](" + self + ":hash/" + d.Digest + ")\n\n")

	if st == cosign.Collecting || !d.Revoked {
		b.WriteString("## Respond\n\n")
		if st == cosign.Collecting {
			b.WriteString("- Signers: [Sign document #" + sid + "](" + self + "$help&func=Sign&id=" + sid + ") and paste the hash of **your** copy\n")
			b.WriteString("- Signers: [Decline](" + self + "$help&func=Decline&id=" + sid + ")\n")
		}
		b.WriteString("- Owner: [Revoke](" + self + "$help&func=Revoke&id=" + sid + ") · [Transfer ownership](" + self + "$help&func=TransferOwnership&id=" + sid + ")\n\n")
	}

	b.WriteString("## History\n\n")
	for _, e := range d.Trail {
		line := ufmt.Sprintf("- %s · block %d · %s **%s**", fmtTime(e.At), e.Height, addrLink(e.Actor), e.Action)
		if e.Detail != "" {
			if e.Action == "transferred" {
				line += " to " + addrLink(address(e.Detail))
			} else {
				line += ": " + sanitize.InlineText(e.Detail)
			}
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n[← All documents](" + self + ")\n")
	res.Write(b.String())
}

func renderHash(res *mux.ResponseWriter, req *mux.Request) {
	raw := req.GetVar("digest")
	d, err := cosign.NormalizeDigest(raw)
	if err != nil {
		res.Write("# Not a SHA-256 fingerprint\n\nA fingerprint is 64 hex characters, as printed by `sha256sum`. [Back to Countersign](" + self + ")\n")
		return
	}
	ids := Lookup(d)
	now := time.Now()
	var b strings.Builder
	b.WriteString("# 🔍 Verify a file\n\n`" + d + "`\n\n")
	if len(ids) == 0 {
		b.WriteString("**No match.** No document with this fingerprint is registered here. If you expected one, the file may have changed: even a one-byte edit gives a different hash.\n\n")
		b.WriteString("[Back to Countersign](" + self + ")\n")
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("**Match found.** This exact file is registered in %d document(s):\n\n", len(ids)))
	b.WriteString(tableHead)
	for _, id := range ids {
		b.WriteString(docRow(docs.Get(idKey(id)).(*cosign.Document), now))
	}
	b.WriteString("\n[Back to Countersign](" + self + ")\n")
	res.Write(b.String())
}

func renderAddr(res *mux.ResponseWriter, req *mux.Request) {
	a := address(req.GetVar("addr"))
	if !a.IsValid() {
		res.Write("# Not an address\n\n[Back to Countersign](" + self + ")\n")
		return
	}
	var ids []int
	if v := byAddr.Get(a.String()); v != nil {
		ids = v.([]int)
	}
	now := time.Now()
	var waiting, rest strings.Builder
	nw, nr := 0, 0
	for i := len(ids) - 1; i >= 0 && nw+nr < addrLimit; i-- {
		d := docs.Get(idKey(ids[i])).(*cosign.Document)
		ans := d.AnswerOf(a)
		if ans != nil && !ans.Answered() && d.StatusAt(now) == cosign.Collecting {
			waiting.WriteString(docRow(d, now))
			nw++
		} else {
			rest.WriteString(docRow(d, now))
			nr++
		}
	}
	var b strings.Builder
	b.WriteString("# 👤 " + shortAddr(a) + "\n\n`" + a.String() + "`\n\n")
	b.WriteString("## Waiting for this address to sign\n\n")
	if nw == 0 {
		b.WriteString("_Nothing to sign._\n\n")
	} else {
		b.WriteString(tableHead + waiting.String() + "\n")
	}
	b.WriteString("## Other documents\n\n")
	if nr == 0 {
		b.WriteString("_None._\n\n")
	} else {
		b.WriteString(tableHead + rest.String() + "\n")
	}
	b.WriteString("[Back to Countersign](" + self + ")\n")
	res.Write(b.String())
}
