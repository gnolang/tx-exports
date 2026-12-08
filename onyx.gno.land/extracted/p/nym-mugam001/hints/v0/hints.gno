package hints

// Unit says how an amount is shown to people and how it travels on chain.
// People read and type amounts in Display units; the realm receives Base
// units; one Display equals 10^Decimals Base. Decimals is a count of decimal
// places from 0 to 18, not a factor, so converting is a move of the decimal
// point that a client can do exactly on text. A client should refuse an
// amount with more decimal places than Decimals rather than round it.
type Unit struct {
	// Display is the unit people read, such as "GNOT". Required, at most 16 runes.
	Display string
	// Base is the unit the chain counts in, such as "ugnot". Required, at most 16 runes.
	Base string
	// Decimals is the number of decimal places between Base and Display, 0 to 18.
	Decimals int
}

// GNOT returns the unit of the native coin: shown as GNOT, sent as ugnot,
// 1 GNOT = 1,000,000 ugnot. Each call returns a new Unit, so no caller can
// change the unit another caller sees.
func GNOT() *Unit {
	return &Unit{Display: "GNOT", Base: "ugnot", Decimals: 6}
}

// Choice is one allowed value for a parameter.
type Choice struct {
	// Value is passed to the function exactly as written. Required, unique
	// within its parameter, valid UTF-8, at most 120 runes.
	Value string
	// Label is what people see instead of Value. Optional, at most 80 runes.
	Label string
}

// Param describes one parameter of a function. Clients match it to the
// function's real parameter by Name; the order of Params does not matter and
// never changes the order of arguments sent.
type Param struct {
	// Name is the parameter's name in the function signature. Required.
	Name string
	// Label is a short title for the input field, at most 80 runes.
	Label string
	// Description explains the parameter, at most 280 runes.
	Description string
	// Example is a sample value shown as a hint, at most 120 runes.
	Example string
	// Unit, when set, says the parameter is an amount in Unit.Base and should
	// be shown and typed in Unit.Display.
	Unit *Unit
	// Choices, when set, lists the allowed values, at most 32.
	Choices []Choice
	// Min and Max are optional inclusive bounds, written as canonical decimal
	// integers in base units: digits with an optional leading minus, no plus
	// sign, no leading zeros, and no "-0". Min must not be above Max.
	Min string
	Max string
	// MaxLen is the longest accepted value in bytes, 0 to 65536. 0 means no limit.
	MaxLen int
}

// Func describes one exported function of a realm. Clients match it to the
// realm's real function by Name.
type Func struct {
	// Name is the function's name. Required, an exported Go identifier.
	Name string
	// Label is a short title for the function, at most 80 runes.
	Label string
	// Description explains what calling the function does, at most 280 runes.
	Description string
	// Send, when set, says the function accepts coins and that people should
	// see and type the amount in Send.Display.
	Send *Unit
	// Params describes some or all of the function's parameters, at most 32.
	Params []Param
}

// Hints is a checked set of function descriptions, ready to publish. Build it
// with New. The zero value holds no functions.
type Hints struct {
	doc string
}

// New checks every description and returns them as Hints. It panics on the
// first rule broken, with a message naming the function, parameter or choice
// at fault, so a realm that builds its hints in a package variable fails at
// deploy instead of publishing hints a client would misread.
//
// The rules:
//   - At most 64 functions, 32 parameters per function and 32 choices per
//     parameter.
//   - A function name is an exported Go identifier, unique within the Hints.
//   - A parameter name is a Go identifier, not a keyword and not "_", unique
//     within its function.
//   - Labels are at most 80 runes, descriptions 280, examples 120, unit
//     Display and Base 16. Display and Base are required. No text may contain
//     a control character (Unicode category Cc). Other text, including
//     invalid UTF-8, is accepted: JSON shows each invalid byte as U+FFFD.
//   - Decimals is 0 to 18.
//   - A choice value is non-empty, valid UTF-8, at most 120 runes and unique
//     within its parameter.
//   - Min and Max, when set, are canonical decimal integers, and Min is not
//     above Max.
//   - MaxLen is 0 to 65536.
//
// New keeps its own copy: changing the caller's slices or units afterwards
// does not change the Hints. It encodes the JSON once, here, so JSON costs
// the same small amount of gas however often it is read.
func New(funcs ...Func) *Hints {
	checkFuncs(funcs)
	return &Hints{doc: encodeDoc(funcs)}
}

// JSON returns the hints as one JSON document, format version 1, with keys in
// a fixed order and optional fields left out when empty:
//
//	{"version":1,"funcs":[{"name":..,"label":..,"description":..,
//	  "send":{"display":..,"base":..,"decimals":..},
//	  "params":[{"name":..,"label":..,"description":..,"example":..,
//	    "unit":{...},"choices":[{"value":..,"label":..}],
//	    "min":..,"max":..,"maxLen":..}]}]}
//
// The same input always gives the same bytes. Strings are escaped per RFC
// 8259, plus every control character, U+2028 and U+2029; each invalid UTF-8
// byte becomes U+FFFD. A nil or zero Hints returns a document with no funcs.
func (h *Hints) JSON() string {
	if h == nil || h.doc == "" {
		return encodeDoc(nil)
	}
	return h.doc
}
