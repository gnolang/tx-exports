// Package faraid computes Islamic inheritance shares (ilm al-fara'id) for the
// closest heirs, as fractions of the estate, with the reasoning for each one.
//
// Covered heirs: husband, wives (up to 4), sons, daughters, father, mother,
// full brothers and full sisters. Covered rules: the fixed Qur'anic shares
// (furud), residuaries ('asabah, including bil-ghair and ma'al-ghair),
// exclusion (hajb) of siblings by a son or the father, the two 'Umariyyah
// cases, proportional reduction ('awl) and return of a surplus (radd).
// Grandparents, grandchildren, half-siblings and more distant relatives are
// not modelled; when they matter, ask a scholar. Debts and funeral costs are
// assumed settled, and bequests (wasiyyah, at most one third) are taken out
// before this calculation by the caller.
package faraid

import "strconv"

// Family lists the surviving heirs.
type Family struct {
	Husband   bool
	Wives     int
	Sons      int
	Daughters int
	Father    bool
	Mother    bool
	Brothers  int // full brothers
	Sisters   int // full sisters
}

// Share is what one class of heir receives.
type Share struct {
	Relation string // "husband", "wife", "son", ...
	Count    int    // how many people share it
	Total    Frac   // the whole class's share of the estate
	Each     Frac   // one person's share
	Basis    string // why
}

// Result is a full distribution.
type Result struct {
	Shares   []Share
	Excluded []string // classes blocked by closer heirs
	Awl      bool     // fixed shares exceeded the estate and were reduced proportionally
	Radd     bool     // a surplus was returned to the fixed-share heirs
	Notes    []string
}

func (f Family) Validate() string {
	if f.Husband && f.Wives > 0 {
		return "the deceased cannot leave both a husband and a wife"
	}
	if f.Wives < 0 || f.Wives > 4 {
		return "wives must be between 0 and 4"
	}
	if f.Sons < 0 || f.Daughters < 0 || f.Brothers < 0 || f.Sisters < 0 {
		return "counts cannot be negative"
	}
	if f.Sons > 50 || f.Daughters > 50 || f.Brothers > 50 || f.Sisters > 50 {
		return "at most 50 heirs of one kind"
	}
	if !f.Husband && f.Wives == 0 && f.Sons == 0 && f.Daughters == 0 && !f.Father && !f.Mother && f.Brothers == 0 && f.Sisters == 0 {
		return "no heirs"
	}
	return ""
}

type part struct {
	rel   string
	count int
	share Frac
	basis string
	fixed bool // a fard share (takes part in 'awl / radd)
	spouse bool
}

// Compute returns each heir class's share. Shares always add up to exactly 1.
func Compute(f Family) Result {
	if msg := f.Validate(); msg != "" {
		panic("faraid: " + msg)
	}
	var res Result
	children := f.Sons+f.Daughters > 0
	siblings := f.Brothers + f.Sisters
	var parts []part

	// spouse
	var spouse Frac
	if f.Husband {
		if children {
			spouse = F(1, 4)
			parts = append(parts, part{"husband", 1, spouse, "1/4: the deceased left children (An-Nisa 4:12)", true, true})
		} else {
			spouse = F(1, 2)
			parts = append(parts, part{"husband", 1, spouse, "1/2: the deceased left no children (An-Nisa 4:12)", true, true})
		}
	}
	if f.Wives > 0 {
		if children {
			spouse = F(1, 8)
			parts = append(parts, part{"wife", f.Wives, spouse, "1/8 shared by the wives: the deceased left children (An-Nisa 4:12)", true, true})
		} else {
			spouse = F(1, 4)
			parts = append(parts, part{"wife", f.Wives, spouse, "1/4 shared by the wives: the deceased left no children (An-Nisa 4:12)", true, true})
		}
	}

	// mother
	if f.Mother {
		switch {
		case children:
			parts = append(parts, part{"mother", 1, F(1, 6), "1/6: the deceased left children (An-Nisa 4:11)", true, false})
		case siblings >= 2:
			parts = append(parts, part{"mother", 1, F(1, 6), "1/6: the deceased left two or more siblings (An-Nisa 4:11)", true, false})
		case f.Father && !spouse.IsZero():
			m := F(1, 1).Sub(spouse).DivInt(3)
			parts = append(parts, part{"mother", 1, m, "a third of what is left after the spouse (" + m.String() + "): the 'Umariyyah case", true, false})
		default:
			parts = append(parts, part{"mother", 1, F(1, 3), "1/3: no children and fewer than two siblings (An-Nisa 4:11)", true, false})
		}
	}

	// father (fixed part)
	if f.Father && children {
		basis := "1/6: the deceased left a son (An-Nisa 4:11)"
		if f.Sons == 0 {
			basis = "1/6, plus whatever is left as residuary: the deceased left daughters but no son"
		}
		parts = append(parts, part{"father", 1, F(1, 6), basis, true, false})
	}

	// daughters as fixed heirs (no son)
	if f.Daughters > 0 && f.Sons == 0 {
		if f.Daughters == 1 {
			parts = append(parts, part{"daughter", 1, F(1, 2), "1/2: an only daughter with no son (An-Nisa 4:11)", true, false})
		} else {
			parts = append(parts, part{"daughter", f.Daughters, F(2, 3), "2/3 shared: two or more daughters with no son (An-Nisa 4:11)", true, false})
		}
	}

	// siblings
	sibBlocked := f.Sons > 0 || f.Father
	if siblings > 0 && sibBlocked {
		by := "the father"
		if f.Sons > 0 {
			by = "a son"
		}
		if f.Brothers > 0 {
			res.Excluded = append(res.Excluded, "brothers (blocked by "+by+")")
		}
		if f.Sisters > 0 {
			res.Excluded = append(res.Excluded, "sisters (blocked by "+by+")")
		}
	}
	if !sibBlocked && f.Brothers == 0 && f.Sisters > 0 && f.Daughters == 0 {
		if f.Sisters == 1 {
			parts = append(parts, part{"sister", 1, F(1, 2), "1/2: an only full sister, no children, father or brother (An-Nisa 4:176)", true, false})
		} else {
			parts = append(parts, part{"sister", f.Sisters, F(2, 3), "2/3 shared: two or more full sisters, no children, father or brother (An-Nisa 4:176)", true, false})
		}
	}

	// sum of fixed shares
	sum := F(0, 1)
	for _, p := range parts {
		sum = sum.Add(p.share)
	}
	one := F(1, 1)

	if sum.Cmp(one) > 0 {
		res.Awl = true
		res.Notes = append(res.Notes, "'Awl: the fixed shares add up to "+sum.String()+", so each is reduced in proportion")
		for i := range parts {
			parts[i].share = parts[i].share.Div(sum)
		}
		sum = one
	}
	residue := one.Sub(sum)

	// residuary ('asabah), closest first
	if !residue.IsZero() {
		switch {
		case f.Sons > 0:
			units := int64(2*f.Sons + f.Daughters)
			unit := residue.DivInt(units)
			parts = append(parts, part{"son", f.Sons, unit.MulInt(int64(2 * f.Sons)), "residuary: sons take what is left" + withDaughters(f.Daughters), false, false})
			if f.Daughters > 0 {
				parts = append(parts, part{"daughter", f.Daughters, unit.MulInt(int64(f.Daughters)), "residuary with their brothers, half a son's share each (An-Nisa 4:11)", false, false})
			}
			residue = F(0, 1)
		case f.Father:
			added := false
			for i := range parts {
				if parts[i].rel == "father" {
					parts[i].share = parts[i].share.Add(residue)
					added = true
				}
			}
			if !added {
				parts = append(parts, part{"father", 1, residue, "residuary: no children, so the father takes what is left", false, false})
			}
			residue = F(0, 1)
		case !sibBlocked && f.Brothers > 0:
			units := int64(2*f.Brothers + f.Sisters)
			unit := residue.DivInt(units)
			parts = append(parts, part{"brother", f.Brothers, unit.MulInt(int64(2 * f.Brothers)), "residuary: full brothers take what is left" + withSisters(f.Sisters), false, false})
			if f.Sisters > 0 {
				parts = append(parts, part{"sister", f.Sisters, unit.MulInt(int64(f.Sisters)), "residuary with their brothers, half a brother's share each (An-Nisa 4:176)", false, false})
			}
			residue = F(0, 1)
		case !sibBlocked && f.Sisters > 0 && f.Daughters > 0:
			parts = append(parts, part{"sister", f.Sisters, residue, "residuary with the daughters ('asabah ma'al-ghair): sisters take what is left", false, false})
			residue = F(0, 1)
		}
	}

	// radd: surplus back to fixed heirs, spouses excluded when anyone else qualifies
	if !residue.IsZero() {
		res.Radd = true
		base := F(0, 1)
		for _, p := range parts {
			if p.fixed && !p.spouse {
				base = base.Add(p.share)
			}
		}
		if base.IsZero() {
			// only a spouse inherits: modern codes return the surplus to the spouse
			for i := range parts {
				parts[i].share = parts[i].share.Add(residue)
			}
			res.Notes = append(res.Notes, "Radd: only a spouse inherits, so the surplus "+residue.String()+" returns to the spouse (as most modern codes rule)")
		} else {
			for i := range parts {
				if parts[i].fixed && !parts[i].spouse {
					parts[i].share = parts[i].share.Add(residue.Mul(parts[i].share.Div(base)))
				}
			}
			res.Notes = append(res.Notes, "Radd: the surplus "+residue.String()+" returns to the blood heirs with fixed shares, in proportion")
		}
	}

	// merge parts of the same relation (father fixed + residue already merged)
	for _, p := range parts {
		merged := false
		for i := range res.Shares {
			if res.Shares[i].Relation == p.rel {
				res.Shares[i].Total = res.Shares[i].Total.Add(p.share)
				res.Shares[i].Basis += "; " + p.basis
				res.Shares[i].Each = res.Shares[i].Total.DivInt(int64(res.Shares[i].Count))
				merged = true
			}
		}
		if !merged {
			res.Shares = append(res.Shares, Share{Relation: p.rel, Count: p.count, Total: p.share, Each: p.share.DivInt(int64(p.count)), Basis: p.basis})
		}
	}
	return res
}

func withDaughters(n int) string {
	if n == 0 {
		return ""
	}
	return ", a son taking twice a daughter's share"
}

func withSisters(n int) string {
	if n == 0 {
		return ""
	}
	return ", a brother taking twice a sister's share"
}

// Sum adds every share; it is always exactly 1.
func (r Result) Sum() Frac {
	s := F(0, 1)
	for _, sh := range r.Shares {
		s = s.Add(sh.Total)
	}
	return s
}

// Describe gives a one-line family summary, e.g. "wife, 2 sons, 1 daughter, mother".
func (f Family) Describe() string {
	var out []string
	add := func(n int, one, many string) {
		if n == 1 {
			out = append(out, one)
		} else if n > 1 {
			out = append(out, strconv.Itoa(n)+" "+many)
		}
	}
	if f.Husband {
		out = append(out, "husband")
	}
	add(f.Wives, "wife", "wives")
	add(f.Sons, "1 son", "sons")
	add(f.Daughters, "1 daughter", "daughters")
	if f.Father {
		out = append(out, "father")
	}
	if f.Mother {
		out = append(out, "mother")
	}
	add(f.Brothers, "1 full brother", "full brothers")
	add(f.Sisters, "1 full sister", "full sisters")
	s := ""
	for i, x := range out {
		if i > 0 {
			s += ", "
		}
		s += x
	}
	return s
}
