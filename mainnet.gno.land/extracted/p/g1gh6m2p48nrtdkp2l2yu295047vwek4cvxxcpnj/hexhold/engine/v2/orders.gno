package engine

import (
	"errors"
	"strconv"
	"strings"
)

// Order kinds.
const (
	OrderRecruit = 'R'
	OrderBuild   = 'B'
	OrderMarch   = 'M'
)

// Order is one instruction of a player for one epoch.
type Order struct {
	Kind     byte
	Tile     int   // where to recruit or build, or where the march starts
	To       int   // march: the neighbouring destination
	Class    int   // recruit: unit class
	Count    int   // recruit: how many
	Building int   // build: building id
	Units    Units // march: who goes
}

// Orders are written as text, so that they can be typed into a transaction and
// hashed for commit-reveal. Orders are separated by ";":
//
//	R:tile:class:count        recruit      R:12:0:5
//	B:tile:building           build        B:12:3
//	M:from:to:s:r:a           march        M:12:13:5:0:2
//
// An empty string means no orders.

// ParseOrders reads the text form. It accepts only the exact form that
// FormatOrders writes, so one set of orders has one spelling.
func ParseOrders(s string) ([]Order, error) {
	if s == "" {
		return nil, nil
	}
	if len(s) > MaxOrders*32 {
		return nil, errors.New("engine: orders text is too long")
	}
	parts := strings.Split(s, ";")
	if len(parts) > MaxOrders {
		return nil, errors.New("engine: at most 8 orders per epoch")
	}
	out := make([]Order, 0, len(parts))
	for _, part := range parts {
		o, err := parseOrder(part)
		if err != nil {
			return nil, err
		}
		out = append(out, o)
	}
	return out, nil
}

// FormatOrders writes orders in their text form.
func FormatOrders(orders []Order) string {
	parts := make([]string, len(orders))
	for i, o := range orders {
		parts[i] = o.String()
	}
	return strings.Join(parts, ";")
}

// String is the text form of one order.
func (o Order) String() string {
	fields := []int{o.Tile}
	switch o.Kind {
	case OrderRecruit:
		fields = append(fields, o.Class, o.Count)
	case OrderBuild:
		fields = append(fields, o.Building)
	case OrderMarch:
		fields = append(fields, o.To, o.Units[Spear], o.Units[Rider], o.Units[Archer])
	}
	s := string(rune(o.Kind))
	for _, f := range fields {
		s += ":" + strconv.Itoa(f)
	}
	return s
}

func parseOrder(s string) (Order, error) {
	bad := errors.New("engine: bad order " + strconv.Quote(s))
	fields := strings.Split(s, ":")
	if len(fields) < 2 || len(fields[0]) != 1 {
		return Order{}, bad
	}
	nums := make([]int, len(fields)-1)
	for i, f := range fields[1:] {
		n, err := strconv.Atoi(f)
		if err != nil || n < 0 || n > MaxStack || strconv.Itoa(n) != f {
			return Order{}, bad
		}
		nums[i] = n
	}

	o := Order{Kind: fields[0][0], Tile: nums[0]}
	switch {
	case o.Kind == OrderRecruit && len(nums) == 3:
		o.Class, o.Count = nums[1], nums[2]
		if o.Class >= NumClasses || o.Count == 0 {
			return Order{}, bad
		}
	case o.Kind == OrderBuild && len(nums) == 2:
		o.Building = nums[1]
	case o.Kind == OrderMarch && len(nums) == 5:
		o.To = nums[1]
		o.Units = Units{nums[2], nums[3], nums[4]}
		if o.Units.Total() == 0 {
			return Order{}, bad
		}
	default:
		return Order{}, bad
	}
	return o, nil
}
