package goban

import (
	"errors"
	"strconv"
	"strings"
)

// SGFMeta holds metadata properties from an SGF FF[4] game record.
type SGFMeta struct {
	Event      string
	Date       string
	BlackName  string
	WhiteName  string
	BlackRank  string
	WhiteRank  string
	Result     string
	Rules      string
	Size       int
	KomiTenths int
	Handicap   int
	Comment    string
}

var ErrInvalidSGF = errors.New("goban: invalid SGF record")

func escapeSGFText(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\\' || c == ']' {
			sb.WriteByte('\\')
		}
		sb.WriteByte(c)
	}
	return sb.String()
}

// EncodeSGF serializes a Board and its metadata into standard SGF FF[4] format.
func EncodeSGF(b *Board, meta SGFMeta) string {
	var sb strings.Builder
	sb.WriteString("(;FF[4]GM[1]CA[UTF-8]")
	sb.WriteString("SZ[")
	sb.WriteString(strconv.Itoa(b.Size))
	sb.WriteString("]")

	komi := meta.KomiTenths
	sb.WriteString("KM[")
	sb.WriteString(formatKomiSGF(komi))
	sb.WriteString("]")

	if meta.Rules != "" {
		sb.WriteString("RU[")
		sb.WriteString(escapeSGFText(meta.Rules))
		sb.WriteString("]")
	} else {
		sb.WriteString("RU[Chinese]")
	}
	if meta.Event != "" {
		sb.WriteString("EV[")
		sb.WriteString(escapeSGFText(meta.Event))
		sb.WriteString("]")
	}
	if meta.Date != "" {
		sb.WriteString("DT[")
		sb.WriteString(escapeSGFText(meta.Date))
		sb.WriteString("]")
	}
	if meta.BlackName != "" {
		sb.WriteString("PB[")
		sb.WriteString(escapeSGFText(meta.BlackName))
		sb.WriteString("]")
	}
	if meta.BlackRank != "" {
		sb.WriteString("BR[")
		sb.WriteString(escapeSGFText(meta.BlackRank))
		sb.WriteString("]")
	}
	if meta.WhiteName != "" {
		sb.WriteString("PW[")
		sb.WriteString(escapeSGFText(meta.WhiteName))
		sb.WriteString("]")
	}
	if meta.WhiteRank != "" {
		sb.WriteString("WR[")
		sb.WriteString(escapeSGFText(meta.WhiteRank))
		sb.WriteString("]")
	}
	if meta.Handicap > 0 {
		sb.WriteString("HA[")
		sb.WriteString(strconv.Itoa(meta.Handicap))
		sb.WriteString("]")
	}
	if meta.Result != "" {
		sb.WriteString("RE[")
		sb.WriteString(escapeSGFText(meta.Result))
		sb.WriteString("]")
	}
	if meta.Comment != "" {
		sb.WriteString("C[")
		sb.WriteString(escapeSGFText(meta.Comment))
		sb.WriteString("]")
	}

	if len(b.SetupBlack) > 0 {
		sb.WriteString("AB")
		for _, p := range b.SetupBlack {
			sb.WriteByte('[')
			sb.WriteString(FormatSGFCoord(p, b.Size))
			sb.WriteByte(']')
		}
	}
	if len(b.SetupWhite) > 0 {
		sb.WriteString("AW")
		for _, p := range b.SetupWhite {
			sb.WriteByte('[')
			sb.WriteString(FormatSGFCoord(p, b.Size))
			sb.WriteByte(']')
		}
	}
	if b.InitialTurn == White {
		sb.WriteString("PL[W]")
	}

	for _, mv := range b.Moves {
		sb.WriteByte(';')
		if mv.Color == White {
			sb.WriteByte('W')
		} else {
			sb.WriteByte('B')
		}
		sb.WriteByte('[')
		if !mv.Pass {
			sb.WriteString(FormatSGFCoord(mv.Point, b.Size))
		}
		sb.WriteByte(']')
	}
	sb.WriteByte(')')
	return sb.String()
}

func formatKomiSGF(komiTenths int) string {
	sign := ""
	if komiTenths < 0 {
		sign = "-"
		komiTenths = -komiTenths
	}
	whole := komiTenths / 10
	frac := komiTenths % 10
	return sign + strconv.Itoa(whole) + "." + strconv.Itoa(frac)
}

func parseKomiSGF(s string) (int, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, nil
	}
	neg := false
	if s[0] == '-' {
		neg = true
		s = s[1:]
	} else if s[0] == '+' {
		s = s[1:]
	}
	dot := strings.IndexByte(s, '.')
	var whole, frac int
	var err error
	if dot < 0 {
		whole, err = strconv.Atoi(s)
		if err != nil {
			return 0, ErrInvalidSGF
		}
	} else {
		if dot > 0 {
			whole, err = strconv.Atoi(s[:dot])
			if err != nil {
				return 0, ErrInvalidSGF
			}
		}
		fracStr := s[dot+1:]
		if len(fracStr) > 0 {
			frac = int(fracStr[0] - '0')
			if frac < 0 || frac > 9 {
				return 0, ErrInvalidSGF
			}
		}
	}
	res := whole*10 + frac
	if neg {
		res = -res
	}
	return res, nil
}

type sgfProp struct {
	key  string
	vals []string
}

type sgfNode struct {
	props []sgfProp
}

// DecodeSGF parses an SGF FF[4] record (following the main line) and replays
// every setup stone and move on a Board.
func DecodeSGF(src string) (*Board, SGFMeta, error) {
	nodes, err := parseSGFMainLine(src)
	if err != nil {
		return nil, SGFMeta{}, err
	}
	if len(nodes) == 0 {
		return nil, SGFMeta{}, ErrInvalidSGF
	}

	meta := SGFMeta{
		Size: 19, // SGF default size
	}

	var setupB []Point
	var setupW []Point
	var explicitTurn Stone
	type rawMove struct {
		color Stone
		coord string
	}
	var rawMoves []rawMove

	// First pass: extract root metadata, setup stones, and moves.
	for idx, n := range nodes {
		for _, p := range n.props {
			if len(p.vals) == 0 {
				continue
			}
			v := p.vals[0]
			switch p.key {
			case "GM":
				if strings.TrimSpace(v) != "1" {
					return nil, SGFMeta{}, ErrInvalidSGF
				}
			case "SZ":
				sz, convErr := strconv.Atoi(strings.TrimSpace(v))
				if convErr != nil || !IsSupportedSize(sz) {
					return nil, SGFMeta{}, ErrInvalidSize
				}
				meta.Size = sz
			case "KM":
				k, kErr := parseKomiSGF(v)
				if kErr != nil {
					return nil, SGFMeta{}, kErr
				}
				meta.KomiTenths = k
			case "HA":
				h, hErr := strconv.Atoi(strings.TrimSpace(v))
				if hErr == nil {
					meta.Handicap = h
				}
			case "EV":
				meta.Event = v
			case "DT":
				meta.Date = v
			case "PB":
				meta.BlackName = v
			case "PW":
				meta.WhiteName = v
			case "BR":
				meta.BlackRank = v
			case "WR":
				meta.WhiteRank = v
			case "RE":
				meta.Result = v
			case "RU":
				meta.Rules = v
			case "C":
				if idx == 0 && meta.Comment == "" {
					meta.Comment = v
				}
			case "PL":
				c := strings.TrimSpace(strings.ToUpper(v))
				if c == "W" {
					explicitTurn = White
				} else if c == "B" {
					explicitTurn = Black
				}
			case "AB":
				pts, pErr := parseSGFPointList(p.vals, meta.Size)
				if pErr != nil {
					return nil, SGFMeta{}, pErr
				}
				setupB = append(setupB, pts...)
			case "AW":
				pts, pErr := parseSGFPointList(p.vals, meta.Size)
				if pErr != nil {
					return nil, SGFMeta{}, pErr
				}
				setupW = append(setupW, pts...)
			case "B":
				rawMoves = append(rawMoves, rawMove{color: Black, coord: v})
			case "W":
				rawMoves = append(rawMoves, rawMove{color: White, coord: v})
			}
		}
	}

	turn := Black
	if explicitTurn != Empty {
		turn = explicitTurn
	} else if len(rawMoves) > 0 {
		turn = rawMoves[0].color
	} else if len(setupB) > 0 && len(setupW) == 0 && meta.Handicap >= 2 {
		turn = White
	}

	var b *Board
	if len(setupB) > 0 || len(setupW) > 0 || turn != Black {
		b, err = NewBoardWithSetup(meta.Size, setupB, setupW, turn)
	} else {
		b, err = NewBoard(meta.Size)
	}
	if err != nil {
		return nil, SGFMeta{}, err
	}

	for _, rm := range rawMoves {
		// In handicap/setup records or rare SGFs where turn jumps, keep board turn synced
		// only if it matches; otherwise if a player plays two moves in a row without an
		// explicit pass in non-standard SGF, reject to enforce strict Go rules.
		if b.Turn != rm.color {
			return nil, SGFMeta{}, ErrInvalidTurn
		}
		pt, isPass, pErr := ParseSGFCoord(rm.coord, b.Size)
		if pErr != nil {
			return nil, SGFMeta{}, pErr
		}
		if isPass {
			if err := b.Pass(); err != nil {
				return nil, SGFMeta{}, err
			}
		} else {
			if _, err := b.Play(pt.X, pt.Y); err != nil {
				return nil, SGFMeta{}, err
			}
		}
	}

	return b, meta, nil
}

func parseSGFPointList(vals []string, size int) ([]Point, error) {
	var pts []Point
	for _, v := range vals {
		if len(v) == 5 && v[2] == ':' {
			// Compressed rectangle [xy:zw]
			p1, isPass1, err1 := ParseSGFCoord(v[:2], size)
			p2, isPass2, err2 := ParseSGFCoord(v[3:], size)
			if err1 != nil || err2 != nil || isPass1 || isPass2 {
				return nil, ErrInvalidSGF
			}
			minX, maxX := p1.X, p2.X
			if minX > maxX {
				minX, maxX = maxX, minX
			}
			minY, maxY := p1.Y, p2.Y
			if minY > maxY {
				minY, maxY = maxY, minY
			}
			for y := minY; y <= maxY; y++ {
				for x := minX; x <= maxX; x++ {
					pts = append(pts, Point{X: x, Y: y})
				}
			}
		} else {
			p, isPass, err := ParseSGFCoord(v, size)
			if err != nil || isPass {
				return nil, ErrInvalidSGF
			}
			pts = append(pts, p)
		}
	}
	return pts, nil
}

// parseSGFMainLine parses the first SGF game tree and follows its main line
// (the first child whenever variations branch).
func parseSGFMainLine(src string) ([]sgfNode, error) {
	i := 0
	n := len(src)
	skipWS := func() {
		for i < n && (src[i] == ' ' || src[i] == '\t' || src[i] == '\r' || src[i] == '\n') {
			i++
		}
	}

	skipWS()
	// Find opening '('
	for i < n && src[i] != '(' {
		i++
	}
	if i >= n {
		return nil, ErrInvalidSGF
	}

	var nodes []sgfNode

	var parseTree func(collect bool) error
	parseTree = func(collect bool) error {
		skipWS()
		if i >= n || src[i] != '(' {
			return ErrInvalidSGF
		}
		i++ // consume '('

		for {
			skipWS()
			if i >= n {
				return ErrInvalidSGF
			}
			if src[i] == ')' {
				i++ // consume ')'
				return nil
			}
			if src[i] == ';' {
				i++ // consume ';'
				node, err := parseNode(src, &i)
				if err != nil {
					return err
				}
				if collect {
					nodes = append(nodes, node)
				}
				continue
			}
			if src[i] == '(' {
				// First child variation belongs to main line if collect is true;
				// subsequent sibling variations are skipped.
				firstChild := true
				for {
					skipWS()
					if i >= n || src[i] != '(' {
						break
					}
					if err := parseTree(collect && firstChild); err != nil {
						return err
					}
					firstChild = false
				}
				continue
			}
			return ErrInvalidSGF
		}
	}

	if err := parseTree(true); err != nil {
		return nil, err
	}
	return nodes, nil
}

func parseNode(src string, idx *int) (sgfNode, error) {
	n := len(src)
	var node sgfNode

	for {
		for *idx < n && (src[*idx] == ' ' || src[*idx] == '\t' || src[*idx] == '\r' || src[*idx] == '\n') {
			*idx++
		}
		if *idx >= n {
			return node, ErrInvalidSGF
		}
		c := src[*idx]
		if c == ';' || c == '(' || c == ')' {
			return node, nil
		}

		// Read property identifier (uppercase ASCII letters, ignoring any stray lowercase in non-standard SGF).
		start := *idx
		for *idx < n && ((src[*idx] >= 'A' && src[*idx] <= 'Z') || (src[*idx] >= 'a' && src[*idx] <= 'z')) {
			*idx++
		}
		if *idx == start {
			return node, ErrInvalidSGF
		}
		key := strings.ToUpper(src[start:*idx])

		var vals []string
		for {
			for *idx < n && (src[*idx] == ' ' || src[*idx] == '\t' || src[*idx] == '\r' || src[*idx] == '\n') {
				*idx++
			}
			if *idx >= n || src[*idx] != '[' {
				break
			}
			*idx++ // consume '['
			var vb strings.Builder
			closed := false
			for *idx < n {
				ch := src[*idx]
				*idx++
				if ch == '\\' {
					if *idx < n {
						vb.WriteByte(src[*idx])
						*idx++
					}
					continue
				}
				if ch == ']' {
					closed = true
					break
				}
				vb.WriteByte(ch)
			}
			if !closed {
				return node, ErrInvalidSGF
			}
			vals = append(vals, vb.String())
		}
		if len(vals) == 0 {
			return node, ErrInvalidSGF
		}
		node.props = append(node.props, sgfProp{key: key, vals: vals})
	}
}
