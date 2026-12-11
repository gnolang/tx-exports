package errand

import (
	"strconv"

	"gno.land/p/onbloc/json/v0"
)

// Field types.
const (
	TypeString  = "string"
	TypeInteger = "integer"
	TypeBoolean = "boolean"
	TypeAddress = "address"
)

// DefaultMaxLength caps string fields that set no MaxLength.
const DefaultMaxLength = 256

// Field is one key of a skill's JSON input.
type Field struct {
	Name        string
	Type        string // TypeString, TypeInteger, TypeBoolean or TypeAddress
	Required    bool
	Description string

	MaxLength int      // strings: maximum length in bytes; 0 means DefaultMaxLength
	Enum      []string // strings: allowed values; empty means any

	HasRange bool // integers: enforce Min <= value <= Max
	Min      int64
	Max      int64
}

// Skill is something the realm can do. It mirrors an A2A AgentSkill, plus
// the typed input the realm enforces.
type Skill struct {
	ID          string
	Name        string
	Description string
	Tags        []string
	Examples    []string // example inputs, as JSON objects
	Input       []Field
	Sync        bool  // finished by the realm in the submitting transaction
	Price       int64 // ugnot the requester sends with each task; async skills only
}

// Card describes the realm as an agent. It mirrors an A2A AgentCard.
type Card struct {
	Name        string
	Description string
	Version     string
	Skills      []Skill
}

func (c Card) copy() Card {
	out := c
	out.Skills = make([]Skill, len(c.Skills))
	for i, s := range c.Skills {
		out.Skills[i] = s.copy()
	}
	return out
}

func (s Skill) copy() Skill {
	out := s
	out.Tags = append([]string{}, s.Tags...)
	out.Examples = append([]string{}, s.Examples...)
	out.Input = make([]Field, len(s.Input))
	for i, f := range s.Input {
		f.Enum = append([]string{}, f.Enum...)
		out.Input[i] = f
	}
	return out
}

func (c *Card) skill(id string) *Skill {
	for i := range c.Skills {
		if c.Skills[i].ID == id {
			return &c.Skills[i]
		}
	}
	return nil
}

// validate panics on a card the Inbox cannot enforce.
func (c Card) validate() {
	if c.Name == "" || len(c.Name) > 64 {
		panic("errand: card name must be 1 to 64 bytes")
	}
	if len(c.Description) > 1024 {
		panic("errand: card description is longer than 1024 bytes")
	}
	if len(c.Skills) == 0 {
		panic("errand: card declares no skill")
	}
	seen := map[string]bool{}
	for _, s := range c.Skills {
		if !isSlug(s.ID, 32) {
			panic("errand: skill id " + strconv.Quote(s.ID) + " must be 1 to 32 of [a-z0-9-]")
		}
		if seen[s.ID] {
			panic("errand: duplicate skill " + s.ID)
		}
		seen[s.ID] = true
		if s.Name == "" {
			panic("errand: skill " + s.ID + " has no name")
		}
		if s.Price < 0 || (s.Price > 0 && s.Sync) {
			panic("errand: skill " + s.ID + ": a price must be positive and is for async skills only")
		}
		names := map[string]bool{}
		for _, f := range s.Input {
			if !isIdent(f.Name) {
				panic("errand: skill " + s.ID + ": field name " + strconv.Quote(f.Name) + " must be 1 to 32 of [A-Za-z0-9_]")
			}
			if names[f.Name] {
				panic("errand: skill " + s.ID + ": duplicate field " + f.Name)
			}
			names[f.Name] = true
			switch f.Type {
			case TypeString:
				if f.HasRange {
					panic("errand: skill " + s.ID + ": field " + f.Name + ": a range applies to integers only")
				}
				if f.MaxLength < 0 || f.MaxLength > MaxInputBytes {
					panic("errand: skill " + s.ID + ": field " + f.Name + ": bad MaxLength")
				}
			case TypeInteger:
				if len(f.Enum) > 0 || f.MaxLength != 0 {
					panic("errand: skill " + s.ID + ": field " + f.Name + ": Enum and MaxLength apply to strings only")
				}
				if f.HasRange && f.Min > f.Max {
					panic("errand: skill " + s.ID + ": field " + f.Name + ": Min > Max")
				}
			case TypeBoolean, TypeAddress:
				if len(f.Enum) > 0 || f.MaxLength != 0 || f.HasRange {
					panic("errand: skill " + s.ID + ": field " + f.Name + ": no constraint applies to " + f.Type)
				}
			default:
				panic("errand: skill " + s.ID + ": field " + f.Name + ": unknown type " + strconv.Quote(f.Type))
			}
		}
		for _, ex := range s.Examples {
			s.check(ex) // an example the realm would refuse is a bug in the card
		}
	}
}

// check panics unless input is a JSON object that satisfies the skill's
// fields: every key declared, every required key present, every value of
// the declared type and within its constraints.
func (s *Skill) check(input string) {
	if len(input) > MaxInputBytes {
		panic("errand: input is longer than " + strconv.Itoa(MaxInputBytes) + " bytes")
	}
	if input == "" {
		input = "{}"
	}
	root, err := json.Unmarshal([]byte(input))
	if err != nil {
		panic("errand: input is not valid JSON: " + err.Error())
	}
	if !root.IsObject() {
		panic("errand: input must be a JSON object")
	}
	root.ObjectEach(func(key string, _ *json.Node) {
		if s.field(key) == nil {
			panic("errand: skill " + s.ID + " has no input field " + strconv.Quote(key))
		}
	})
	for _, f := range s.Input {
		if !root.HasKey(f.Name) {
			if f.Required {
				panic("errand: input field " + f.Name + " is required")
			}
			continue
		}
		v, _ := root.GetKey(f.Name)
		if v.IsNull() {
			if f.Required {
				panic("errand: input field " + f.Name + " is required")
			}
			continue
		}
		f.checkValue(v)
	}
}

func (f Field) checkValue(v *json.Node) {
	switch f.Type {
	case TypeString, TypeAddress:
		if !v.IsString() {
			panic("errand: input field " + f.Name + " must be a string")
		}
		str := v.MustString()
		if f.Type == TypeAddress {
			if !address(str).IsValid() {
				panic("errand: input field " + f.Name + " is not a valid address")
			}
			return
		}
		max := f.MaxLength
		if max == 0 {
			max = DefaultMaxLength
		}
		if len(str) > max {
			panic("errand: input field " + f.Name + " is longer than " + strconv.Itoa(max) + " bytes")
		}
		if f.Required && str == "" {
			panic("errand: input field " + f.Name + " is required")
		}
		if len(f.Enum) > 0 && !contains(f.Enum, str) {
			panic("errand: input field " + f.Name + " must be one of " + joinQuoted(f.Enum))
		}
	case TypeInteger:
		if !v.IsNumber() {
			panic("errand: input field " + f.Name + " must be an integer")
		}
		n := v.MustNumeric()
		if n != float64(int64(n)) || n > 9007199254740992 || n < -9007199254740992 {
			panic("errand: input field " + f.Name + " must be an integer")
		}
		if f.HasRange && (int64(n) < f.Min || int64(n) > f.Max) {
			panic("errand: input field " + f.Name + " must be between " +
				strconv.FormatInt(f.Min, 10) + " and " + strconv.FormatInt(f.Max, 10))
		}
	case TypeBoolean:
		if !v.IsBool() {
			panic("errand: input field " + f.Name + " must be true or false")
		}
	}
}

func (s *Skill) field(name string) *Field {
	for i := range s.Input {
		if s.Input[i].Name == name {
			return &s.Input[i]
		}
	}
	return nil
}

// String returns the string value of key in a validated input, or "".
func String(input, key string) string {
	root, err := json.Unmarshal([]byte(input))
	if err != nil || !root.HasKey(key) {
		return ""
	}
	v, _ := root.GetKey(key)
	if !v.IsString() {
		return ""
	}
	return v.MustString()
}

// Int returns the integer value of key in a validated input, or 0.
func Int(input, key string) int64 {
	root, err := json.Unmarshal([]byte(input))
	if err != nil || !root.HasKey(key) {
		return 0
	}
	v, _ := root.GetKey(key)
	if !v.IsNumber() {
		return 0
	}
	return int64(v.MustNumeric())
}

// Bool returns the boolean value of key in a validated input, or false.
func Bool(input, key string) bool {
	root, err := json.Unmarshal([]byte(input))
	if err != nil || !root.HasKey(key) {
		return false
	}
	v, _ := root.GetKey(key)
	return v.IsBool() && v.MustBool()
}

func isSlug(s string, max int) bool {
	if s == "" || len(s) > max {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}

func isIdent(s string) bool {
	if s == "" || len(s) > 32 {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_') {
			return false
		}
	}
	return true
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func joinQuoted(list []string) string {
	out := ""
	for i, x := range list {
		if i > 0 {
			out += ", "
		}
		out += strconv.Quote(x)
	}
	return out
}
