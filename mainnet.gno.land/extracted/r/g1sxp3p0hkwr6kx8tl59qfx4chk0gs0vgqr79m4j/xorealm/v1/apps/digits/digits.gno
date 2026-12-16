// Package digits reads handwritten digits on-chain with a binary neural net
// (784-1024-1024-10) stored in the XORealm Model Hub and pinned by its SHA-256.
//
// Classify is free: call it with a vm/qeval query, no wallet needed.
// Record runs the same evaluation in a transaction and keeps a receipt (the
// input, the scores, the class, the hub ID of the pinned model, the
// height and the caller),
// which Render draws and which anyone can replay with qeval.
//
// Input: 98 bytes as 196 hex characters. Bit i (i = row*28 + col of the 28x28
// image) is byte i/8, bit i%8, set when the pixel is ink. tools/encode_digit.py
// and the web page turn a drawing into this input.
package digits

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"

	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/hub"
)

// ModelSha256 pins the digit net: Classify and Record run only the hub
// model with exactly this hash.
const ModelSha256 = "2a337252f7eea86c151d0939e34e8ca1294cc7057f2ec4ec5df94b413732f732"

// MaxReceipts is the number of receipts kept; a new receipt replaces the
// oldest once the limit is reached.
const MaxReceipts = 500

const inputHexLen = 196

// receipt is one recorded classification.
type receipt struct {
	input  string // hex
	scores []int
	class  int
	model  int // hub model ID
	height int64
	caller address
}

var (
	receipts = make([]*receipt, MaxReceipts) // ring, receipt n at index (n-1) % MaxReceipts
	total    int                             // receipts recorded so far; receipt numbers start at 1
	selfPath string
)

// modelID returns the hub ID of the pinned model.
// Panics: "digits: model not registered".
func modelID() int {
	id := hub.ByHash(ModelSha256)
	if id == 0 {
		panic("digits: model not registered")
	}
	return id
}

// checkInput panics with "digits: input must be 196 hex characters" unless
// inputHex has the length of a 98-byte input. Hex validity is checked by the
// engine ("gm: bad input hex").
func checkInput(inputHex string) {
	if len(inputHex) != inputHexLen {
		panic("digits: input must be 196 hex characters")
	}
}

// Classify returns "class=<k> scores=<s0>,...,<s9> model=<sha256>" for a
// 98-byte hex input, evaluated by the pinned model. Non-crossing: call it
// with vm/qeval for free, or from another realm.
// Panics: "digits: model not registered", "digits: input must be 196 hex
// characters", "gm: bad input hex".
func Classify(inputHex string) string {
	checkInput(inputHex)
	return hub.Eval(modelID(), inputHex)
}

// A paid listing must not stall this realm (the hub lets the first uploader
// set a fee): with a fee, it falls back to the free read, which counts no use.
func useModel(cur realm, id int, in string) ([]int, int) {
	if hub.Fee(id) == 0 {
		return hub.Use(cross(cur), id, in, 0)
	}
	return hub.EvalHexScores(id, in)
}

// Record classifies inputHex like Classify, stores a receipt, emits a
// "DigitRead" event and returns the receipt number. Anyone may call it.
// Panics as Classify does.
func Record(cur realm, inputHex string) int {
	noFunds(cur)
	checkInput(inputHex)
	id := modelID()
	scores, class := useModel(cur, id, inputHex)
	total++
	receipts[(total-1)%MaxReceipts] = &receipt{input: strings.ToLower(inputHex), scores: scores, class: class,
		model: id, height: runtime.ChainHeight(), caller: cur.Previous().Address()}
	chain.Emit("DigitRead", "receipt", strconv.Itoa(total), "class", strconv.Itoa(class),
		"model", ModelSha256)
	return total
}

// Count returns the number of receipts recorded so far (including any
// replaced by newer ones).
func Count() int { return total }

// Receipt returns receipt n's class, scores, input hex and height.
// Panics: "digits: receipt not found" (never recorded or already replaced).
func Receipt(n int) (class int, scores string, inputHex string, height int64) {
	r := get(n)
	return r.class, hub.JoinInts(r.scores), r.input, r.height
}

func get(n int) *receipt {
	if n < 1 || n > total || n <= total-MaxReceipts {
		panic("digits: receipt not found")
	}
	return receipts[(n-1)%MaxReceipts]
}

// ---- Render ----

var router = mux.NewRouter()

func init(cur realm) {
	selfPath = cur.PkgPath()
	router.HandleFunc("", renderHome)
	router.HandleFunc("receipt/{n}", renderReceipt)
}

// Render returns the home page ("") or a receipt page ("receipt/<n>").
func Render(path string) string { return router.Render(path) }

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# XORealm digits\n\n")
	b.WriteString("A neural net reads handwritten digits inside this realm. The model (784-1024-1024-10 bit layers, 242,989 bytes, 98.34% on the MNIST test set) lives in the XORealm Model Hub, pinned by SHA-256 `" + ModelSha256 + "`.\n\n")
	b.WriteString("- **Free read:** `vm/qeval` → `" + selfPath + ".Classify(\"<196 hex chars>\")`\n")
	b.WriteString("- **On-chain receipt:** call `Record(<hex>)`; each receipt can be replayed with the same qeval.\n\n")
	b.WriteString("## Latest receipts\n\n")
	if total == 0 {
		b.WriteString("No receipts yet.\n")
	} else {
		b.WriteString("| Receipt | Class | Height |\n|---|---|---|\n")
		for n := total; n > 0 && n > total-10 && n > total-MaxReceipts; n-- {
			r := get(n)
			b.WriteString("| [" + strconv.Itoa(n) + "](" + strings.TrimPrefix(selfPath, "gno.land") + ":receipt/" + strconv.Itoa(n) + ") | " + strconv.Itoa(r.class) +
				" | " + strconv.FormatInt(r.height, 10) + " |\n")
		}
	}
	res.Write(b.String())
}

func renderReceipt(res *mux.ResponseWriter, req *mux.Request) {
	n, err := strconv.Atoi(req.GetVar("n"))
	if err != nil || strconv.Itoa(n) != req.GetVar("n") || n < 1 || n > total || n <= total-MaxReceipts {
		res.Write("# Receipt not found\n")
		return
	}
	r := get(n)
	var b strings.Builder
	b.WriteString("# Receipt " + strconv.Itoa(n) + ": the net read **" + strconv.Itoa(r.class) + "**\n\n")
	b.WriteString(drawInput(r.input) + "\n\n")
	b.WriteString("| Digit | Score |\n|---|---|\n")
	for d, s := range r.scores {
		mark := ""
		if d == r.class {
			mark = " ◀"
		}
		b.WriteString("| " + strconv.Itoa(d) + " | " + strconv.Itoa(s) + mark + " |\n")
	}
	b.WriteString("\nModel " + strconv.Itoa(r.model) + " (`" + ModelSha256 + "`), height " +
		strconv.FormatInt(r.height, 10) + ", recorded by " + r.caller.String() + ".\n\n")
	b.WriteString("## Replay it\n\nAnyone can re-run this exact evaluation for free:\n\n```\ngnokey query vm/qeval -remote <RPC> -data '" +
		selfPath + ".Classify(\"" + r.input + "\")'\n```\n")
	res.Write(b.String())
}

// drawInput renders the 28x28 input bits as an SVG image: one 10x10 square
// per ink pixel.
func drawInput(inputHex string) string {
	c := svg.NewCanvas(280, 280).WithViewBox(0, 0, 28, 28)
	c.Append(svg.NewRectangle(0, 0, 28, 28, "#111"))
	var d strings.Builder
	for i := 0; i < 784; i++ {
		nib := hexVal(inputHex[2*(i/8)+1-((i%8)/4)])
		if (nib>>uint(i%4))&1 == 1 {
			d.WriteString("M" + strconv.Itoa(i%28) + " " + strconv.Itoa(i/28) + "h1v1h-1z")
		}
	}
	if d.Len() > 0 {
		c.Append(svg.NewPath(d.String(), "#f5f5f5"))
	}
	return c.Render("digit input")
}

// hexVal returns the value of one hex digit (input is validated by the engine).
func hexVal(c byte) int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10
	}
	return 0
}

// noFunds refuses ugnot attached to a call that takes none. Coins sent with a
// direct user call land in this realm, and no balance would record them.
// Calls from other realms are not affected (their coins never reach here).
// Panics: "digits: this call takes no ugnot".
func noFunds(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("digits: this call takes no ugnot")
	}
}
