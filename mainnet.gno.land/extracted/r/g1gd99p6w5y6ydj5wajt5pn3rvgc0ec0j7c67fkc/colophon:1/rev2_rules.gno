package colophon

import (
	"strings"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
)

func bindTarget(path, key string, spec *LivingSpec) {
	binding := path + "\n" + key
	if targetBindings.Get(binding) != nil {
		panic("colophon: parameter already has an authoritative spec")
	}
	target, exists := getTarget(path)
	if !exists {
		panic("colophon: target is not registered")
	}
	live, found := target.GetGovernedParam(key)
	value, count, declared := diff.FindParamValue(spec.Content, key)
	if !found || !declared || count != 1 || live != value {
		panic("colophon: authoritative directive does not match target")
	}
	targetBindings.Set(binding, spec.ID)
}

// BindTargetParameter lets a registered target authorize one canonical spec.
func BindTargetParameter(cur realm, key string, charterID, specID int64) {
	prev := cur.Previous()
	spec := mustGetSpec(specID)
	if !prev.IsCode() || spec.CharterID != charterID {
		panic("colophon: binding requires target realm and matching charter")
	}
	bindTarget(prev.PkgPath(), key, spec)
}

func ownsParameter(spec *LivingSpec, path, key string) bool {
	id := targetBindings.Get(path + "\n" + key)
	return id != nil && id.(int64) == spec.ID
}

func directives(text string) (map[string]string, bool) {
	values := make(map[string]string)
	for _, line := range diff.SplitLines(text) {
		if !strings.HasPrefix(strings.TrimSpace(line), "@param[") {
			continue
		}
		key, value, ok := diff.ParseParamLine(line)
		if !ok {
			return nil, false
		}
		if _, duplicate := values[key]; duplicate {
			return nil, false
		}
		values[key] = value
	}
	return values, true
}

func preservesDirectives(before, after string, action ActionSpec) bool {
	old, ok := directives(before)
	next, valid := directives(after)
	if !ok || !valid || len(old) != len(next) {
		return false
	}
	for key, value := range old {
		want := value
		if action.HasAction && action.ParamKey == key {
			if value != action.ExpectedOldVal {
				return false
			}
			want = action.ProposedNewVal
		}
		got, exists := next[key]
		if !exists || got != want {
			return false
		}
	}
	return true
}

func executionThreshold(c *Charter, pr *PatchPR) conviction.ThresholdResult {
	return thresholdForTreasury(c, pr, c.GovernanceTreasuryUgnot)
}

func thresholdForTreasury(c *Charter, pr *PatchPR, treasury int64) conviction.ThresholdResult {
	supply := c.TotalShares
	if pr.Status == StatusTimelocked {
		supply = pr.QueuedShareSupply
	}
	result := conviction.ComputeThreshold(c.Params, pr.Tier, pr.RequestedUgnot, treasury, supply)
	if pr.Status == StatusTimelocked && result.Threshold < pr.QueuedThreshold {
		result.Threshold = pr.QueuedThreshold
	}
	if pr.Status == StatusTimelocked && supply <= 0 {
		result.Passable = false
	}
	return result
}

// Exact, unique level-two headings are stable section identifiers. Dependency
// declarations use a standalone @depends[heading] line.
func sections(text string) ([]string, map[string]string, bool) {
	order := []string{""}
	bodies := make(map[string]string)
	current := ""
	for _, line := range diff.SplitLines(text) {
		if strings.HasPrefix(strings.TrimSpace(line), "~~~") || strings.HasPrefix(strings.TrimSpace(line), "\x60\x60\x60") {
			return nil, nil, false
		}
		if strings.HasPrefix(line, "## ") {
			name := strings.TrimSpace(strings.TrimPrefix(line, "## "))
			if _, seen := bodies[name]; seen || name == "" {
				return nil, nil, false
			}
			order = append(order, name)
			bodies[name] = ""
			current = name
			continue
		}
		bodies[current] += line + "\n"
	}
	return order, bodies, true
}

func sameLines(left, right []string) bool {
	if len(left) != len(right) {
		return false
	}
	for i, line := range left {
		if line != right[i] {
			return false
		}
	}
	return true
}

func protectDependencies(marked map[string]bool, order []string, sections map[string]string) bool {
	for range order {
		for _, name := range order {
			if !marked[name] {
				continue
			}
			for _, line := range diff.SplitLines(sections[name]) {
				line = strings.TrimSpace(line)
				if strings.Contains(line, "](#") {
					return false
				}
				if !strings.HasPrefix(line, "@depends[") {
					continue
				}
				if !strings.HasSuffix(line, "]") {
					return false
				}
				dep := strings.TrimSpace(line[len("@depends[") : len(line)-1])
				if _, exists := sections[dep]; !exists || dep == "" {
					return false
				}
				marked[dep] = true
			}
		}
	}
	return true
}

func independentRebase(spec *LivingSpec, pr *PatchPR) bool {
	baseIndex := pr.BaseVersion - 1
	if baseIndex < 0 || baseIndex >= int64(len(spec.Revisions)) ||
		spec.Revisions[baseIndex].Version != pr.BaseVersion {
		return false
	}
	base := spec.Revisions[baseIndex].Content
	proposed, err := diff.ApplyPatch(base, pr.Patch)
	if err != nil {
		return false
	}
	order, before, ok := sections(base)
	nextOrder, after, valid := sections(proposed)
	if !ok || !valid || !sameLines(order, nextOrder) {
		return false
	}
	protected := make(map[string]bool)
	for _, name := range order {
		if before[name] != after[name] {
			if name == "" {
				return false
			}
			protected[name] = true
		}
	}
	if !protectDependencies(protected, order, before) || !protectDependencies(protected, order, after) {
		return false
	}
	for i := int(baseIndex) + 1; i < len(spec.Revisions); i++ {
		current := spec.Revisions[i]
		previous := spec.Revisions[i-1].Content
		if current.ExecutedAction != "" || !preservesDirectives(previous, current.Content, ActionSpec{}) {
			return false
		}
		curOrder, currentSections, ok := sections(current.Content)
		prevOrder, prev, valid := sections(previous)
		if !ok || !valid || !sameLines(order, curOrder) || !sameLines(order, prevOrder) {
			return false
		}
		for _, name := range order {
			if prev[name] != currentSections[name] && (name == "" || protected[name] ||
				strings.Contains(prev[name], "@param[") || strings.Contains(currentSections[name], "@param[")) {
				return false
			}
		}
	}
	return true
}

func sameHunkEdits(before, after string, original diff.Patch) bool {
	actual, err := diff.CreatePatch(before, after)
	if err != nil || len(actual.Hunks) != len(original.Hunks) {
		return false
	}
	for i, hunk := range original.Hunks {
		if !sameLines(hunk.Added, actual.Hunks[i].Added) || !sameLines(hunk.Deleted, actual.Hunks[i].Deleted) {
			return false
		}
	}
	return true
}
