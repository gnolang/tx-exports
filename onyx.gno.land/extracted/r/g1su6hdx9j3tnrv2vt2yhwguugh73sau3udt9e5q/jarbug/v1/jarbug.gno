// Package jarbug is a broken successor of jar/v0, kept to show what Molt does
// when an upgrade loses data. Its import code adds a 16-byte limit on notes
// and applies it by cutting longer notes short, a quiet loss of the kind a
// schema change can bring.
//
// Molt notices. Finish refuses, the transaction is undone, and v0 keeps its
// jars and coins. If nobody fixes the move, anyone can thaw v0 after its
// deadline, and this realm can never be announced as v0's successor again.
package jarbug

import (
	"strconv"
	"strings"

	"gno.land/p/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/molt/v0"
	"gno.land/p/nt/avl/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
)

const (
	predecessor = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	maxNote     = 16 // the new, shorter limit
)

type Jar struct {
	Amount int64
	Opened int64
	Note   string
}

var (
	jars  = avl.NewTree() // address -> *Jar
	total int64
	snk   *molt.Sink
)

func init(cur realm) {
	snk = molt.NewSink(0, cur, predecessor, importer{})
}

// Pull copies up to max records from v0.
func Pull(cur realm, max int) int {
	return snk.Ingest(0, cur, jarv0.Export(cross(cur), max))
}

// Finish tries to seal v0. Molt refuses it whenever a note was cut.
func Finish(cur realm) {
	snk.Prepare(0, cur)
	count, digest, coins := jarv0.Seal(cross(cur))
	snk.Finish(0, cur, count, digest, coins)
}

// Status is pending, importing or open.
func Status() string { return snk.State().String() }

// Move is the state of the move as JSON, for clients: {"in": sink}.
func Move() string { return `{"in":` + snk.JSON() + `}` }

type importer struct{}

func (importer) Put(key, value string) {
	addr := strings.TrimPrefix(key, "jar/")
	parts := strings.SplitN(value, ":", 3)
	if len(parts) != 3 {
		panic("jarbug: malformed record " + key)
	}
	amount, _ := strconv.ParseInt(parts[0], 10, 64)
	opened, _ := strconv.ParseInt(parts[1], 10, 64)
	note := parts[2]
	if len(note) > maxNote {
		note = note[:maxNote] // the bug
	}
	jars.Set(addr, &Jar{Amount: amount, Opened: opened, Note: note})
	total += amount
}

func (importer) Get(key string) (string, bool) {
	v := jars.Get(strings.TrimPrefix(key, "jar/"))
	if v == nil {
		return "", false
	}
	j := v.(*Jar)
	return strconv.FormatInt(j.Amount, 10) + ":" + strconv.FormatInt(j.Opened, 10) + ":" + j.Note, true
}

func (importer) Escrow() int64 { return total }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Jar v1 (broken)\n\n")
	b.WriteString("This successor cuts notes longer than 16 bytes while it imports them. " +
		"Molt compares what it stored with what v0 sealed, so `Finish` fails and v0 keeps everything. " +
		"Once v0's deadline passes, anyone can thaw v0, and this realm can never take over: " +
		"[v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) then lists it under *Stopped moves*.\n\n")
	b.WriteString(snk.Banner())
	if jars.Size() > 0 {
		b.WriteString("## Copied so far\n\n| Owner | Note as stored |\n| --- | --- |\n")
		jars.Iterate("", "", func(addr string, v any) bool {
			b.WriteString("| " + addr + " | " + strings.ReplaceAll(v.(*Jar).Note, "|", "\\|") + " |\n")
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("<gno-form exec=\"Pull\">\n  <gno-input name=\"max\" type=\"number\" value=\"50\" description=\"Records per call, up to 100\" />\n</gno-form>\n\n")
	b.WriteString("<gno-form exec=\"Finish\">\n</gno-form>\n\n")
	return b.String()
}
