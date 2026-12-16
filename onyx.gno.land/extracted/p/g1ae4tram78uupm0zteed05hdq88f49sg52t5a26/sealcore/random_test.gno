package sealcore

import (
	"strconv"
	"testing"
)

// Randomised sequence test. A small reference model, written from the rules
// R1..R6 alone, predicts for every step whether the registry accepts it and
// what the binding looks like afterwards. After every step the test also
// checks rule-level properties that do not depend on the model.

type lcg struct{ x uint64 }

func (g *lcg) next() uint64 {
	g.x = g.x*6364136223846793005 + 1442695040888963407
	return g.x >> 33
}

func (g *lcg) n(m int) int { return int(g.next() % uint64(m)) }

type mdl struct {
	bound   bool
	tier    int
	ri      int
	commitH int64
	bindH   int64
	epoch   int
	leaves  uint64
	commits map[string]int64
	hist    map[int]bool // root sets this account was ever bound to
}

func (m *mdl) final(now int64) bool {
	if !m.bound {
		return false
	}
	w := int64(20)
	if m.tier == TierKey {
		w = 40
	}
	return now >= m.bindH+w
}

var sgs = []*tsigner{sgA, sgB, sgC, sgD}

func ckey(ri, si int) string { return strconv.Itoa(ri) + "/" + strconv.Itoa(si) }

func commitOf(ri, si int) (string, string) {
	sha, kec := roots(sgs[ri])
	return commitHex(tvAddr00, sha, kec, salt(byte(si)), tvAcct0Pub, tvAcct0Chain),
		ancCommitHex(tvAddr00, sha, kec, salt(byte(si)), tvKCoin, tvCCoin)
}

func sameView(a, b BindingView) bool {
	return a.Bound == b.Bound && a.Final == b.Final && a.Tier == b.Tier && a.RootShaHex == b.RootShaHex && a.RootKecHex == b.RootKecHex &&
		a.CommitHeight == b.CommitHeight && a.BindHeight == b.BindHeight && a.FinalHeight == b.FinalHeight && a.Epoch == b.Epoch &&
		a.LeafMask == b.LeafMask && a.Overrides == b.Overrides
}

// pick draws an operation code: 0,1 tick; 2 commit; 3 key; 4 xpub; 5 ancestor; 6..8 authorize; 9 rotate.
func pick(g *lcg) int {
	table := []int{0, 0, 1, 2, 2, 2, 3, 4, 4, 5, 5, 6, 6, 7, 8, 9, 9}
	return table[g.n(len(table))]
}

func runRandom(t *testing.T, seed uint64, episodes, steps int) {
	g := &lcg{x: seed}
	counts := map[string]int{}
	okCounts := map[string]int{}
	for ep := 0; ep < episodes; ep++ {
		runEpisode(t, g, seed, steps, counts, okCounts)
	}
	// the run must have exercised the interesting paths, and had them accepted
	for _, n := range []string{"key", "xpub", "ancestor", "authorize", "rotate"} {
		if counts[n] == 0 || okCounts[n] == 0 {
			t.Fatal("seed " + strconv.FormatUint(seed, 10) + ": operation never drawn or never accepted: " + n)
		}
	}
	t.Log("seed " + strconv.FormatUint(seed, 10) + " drawn " + strconv.Itoa(counts["key"]) + " key, " + strconv.Itoa(counts["xpub"]) + " xpub, " +
		strconv.Itoa(counts["ancestor"]) + " ancestor, " + strconv.Itoa(counts["authorize"]) + " authorize, " + strconv.Itoa(counts["rotate"]) +
		" rotate; accepted " + strconv.Itoa(okCounts["key"]) + "/" + strconv.Itoa(okCounts["xpub"]) + "/" + strconv.Itoa(okCounts["ancestor"]) + "/" +
		strconv.Itoa(okCounts["authorize"]) + "/" + strconv.Itoa(okCounts["rotate"]))
}

func runEpisode(t *testing.T, g *lcg, seed uint64, steps int, counts, okCounts map[string]int) {
	r := newR(t)
	m := &mdl{commits: map[string]int64{}, hist: map[int]bool{}}
	now := int64(100)
	where := func(step int, name string) string {
		return "seed " + strconv.FormatUint(seed, 10) + " step " + strconv.Itoa(step) + " op " + name + " at height " + strconv.FormatInt(now, 10) + ": "
	}

	for step := 0; step < steps; step++ {
		prev := r.Binding(tvAddr00, now)
		op := pick(g)
		var name string
		var err error
		want := false // the model's verdict
		rotated := false

		switch op {
		case 0, 1: // time passes: a binding must not change by itself
			now += int64(1 + g.n(9))
			if g.n(10) == 0 {
				now += 40 // sometimes jump past a window
			}
			if e := r.CheckInvariants(now); e != nil {
				t.Fatal(where(step, "tick") + e.Error())
			}
			after := r.Binding(tvAddr00, now)
			if prev.Bound && (after.RootShaHex != prev.RootShaHex || after.Tier != prev.Tier || after.BindHeight != prev.BindHeight || after.LeafMask != prev.LeafMask) {
				t.Fatal(where(step, "tick") + "time alone changed a binding")
			}
			counts["tick"]++
			continue
		case 2: // commit
			ri, si := g.n(4), 1+g.n(3)
			if _, ok := m.commits[ckey(ri, si)]; !ok {
				m.commits[ckey(ri, si)] = now
			}
			cx, ca := commitOf(ri, si)
			if _, _, err = r.Commit(alice, cx, now); err != nil {
				t.Fatal(where(step, "commit") + err.Error())
			}
			if _, _, err = r.Commit(alice, ca, now); err != nil {
				t.Fatal(where(step, "commit") + err.Error())
			}
			counts["commit"]++
			continue
		case 3: // key seal
			name = "key"
			ri := g.n(4)
			sha, kec := roots(sgs[ri])
			want = !m.bound
			_, err = r.SealWithKey(keyIn(tvAddr00, sha, kec), now)
			if want {
				m.bound, m.tier, m.ri, m.commitH, m.bindH = true, TierKey, ri, 0, now
				m.hist[ri] = true
			}
		case 4, 5: // xpub seal / ancestor seal
			ri, si := g.n(4), 1+g.n(3)
			sha, kec := roots(sgs[ri])
			tier := TierXpub
			name = "xpub"
			if op == 5 {
				tier, name = TierAncestor, "ancestor"
			}
			c, has := m.commits[ckey(ri, si)]
			want = has && c < now && now-c >= 5
			if want && m.bound {
				switch {
				case m.final(now): // R5
					want = false
				case tier > m.tier: // R2: a strictly higher tier replaces
				case tier == TierAncestor && m.tier == TierAncestor && c < m.commitH: // R2: a strictly earlier ancestor commit
				default: // R3: the first binding of a tier stands
					want = false
				}
			}
			if tier == TierXpub {
				_, err = r.SealWithXpub(xpubIn(tvAddr00, sha, kec, salt(byte(si))), now)
			} else {
				_, err = r.Escalate(escIn(bob, sha, kec, salt(byte(si))), now)
			}
			if want {
				m.bound, m.tier, m.ri, m.commitH, m.bindH = true, tier, ri, c, now // R2, R4
				m.hist[ri] = true
			}
		case 6, 7, 8: // authorize
			name = "authorize"
			leaf := g.n(5)
			if leaf == 4 {
				leaf = 63 // reserved for Rotate: Authorize must always refuse it
			}
			payload := "pay:" + strconv.Itoa(step)
			signer := sgs[m.ri]
			tamper := g.n(4) == 0
			want = m.bound && m.final(now) && m.leaves&(uint64(1)<<uint(leaf)) == 0 && !tamper && leaf != 63
			sha, kec := roots(signer)
			msg := AuthMessage(tvChainID, testInstance, testConsumer, tvAddr00, sha, kec, m.epoch, leaf, payload)
			if tamper {
				msg += "x"
			}
			proof := signer.Sign([]byte(msg), leaf)
			err = r.Authorize(tvAddr00, leaf, testConsumer, payload, proof, now)
			if want {
				m.leaves |= uint64(1) << uint(leaf)
			}
		case 9: // rotate
			name = "rotate"
			leaf := 63
			if g.n(6) == 0 {
				leaf = g.n(4) // a wrong leaf for Rotate must be refused
			}
			rj := g.n(4)
			shaN, kecN := roots(sgs[rj])
			shaC, kecC := roots(sgs[m.ri])
			msg := AuthMessage(tvChainID, testInstance, testInstance, tvAddr00, shaC, kecC, m.epoch, leaf, RotatePayload(shaN, kecN))
			proof := sgs[m.ri].Sign([]byte(msg), leaf)
			want = m.bound && m.final(now) && leaf == 63 && !m.hist[rj] && m.leaves&(uint64(1)<<uint(leaf)) == 0
			_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: shaN, NewKecHex: kecN, Leaf: leaf, Proof: proof}, now)
			if want {
				m.ri, m.leaves = rj, 0
				m.epoch++
				m.hist[rj] = true
				rotated = true
			}
		}
		counts[name]++
		if (err == nil) != want {
			e := "nil"
			if err != nil {
				e = err.Error()
			}
			t.Fatal(where(step, name) + "model says ok=" + strconv.FormatBool(want) + ", registry says " + e)
		}
		if want {
			okCounts[name]++
		}

		// the registry agrees with the model
		v := r.Binding(tvAddr00, now)
		if v.Bound != m.bound {
			t.Fatal(where(step, name) + "bound mismatch")
		}
		if m.bound {
			sha, kec := roots(sgs[m.ri])
			if v.Tier != m.tier || v.RootShaHex != sha || v.RootKecHex != kec || v.CommitHeight != m.commitH || v.BindHeight != m.bindH ||
				v.Epoch != m.epoch || v.LeafMask != m.leaves || v.Final != m.final(now) {
				t.Fatal(where(step, name) + "binding differs from the model")
			}
		}
		if e := r.CheckInvariants(now); e != nil {
			t.Fatal(where(step, name) + e.Error())
		}

		// rule-level properties, independent of the model
		if prev.Bound {
			if v.Tier < prev.Tier && !rotated {
				t.Fatal(where(step, name) + "tier decreased")
			}
			if prev.Final && !want && !sameView(prev, v) { // R5: a refused step changes nothing
				t.Fatal(where(step, name) + "final binding changed by a refused step")
			}
			if prev.Final && want && name != "authorize" && name != "rotate" {
				t.Fatal(where(step, name) + "a final binding was replaced (R5)")
			}
			if v.BindHeight != prev.BindHeight && (prev.Final || v.BindHeight != now || !want) {
				t.Fatal(where(step, name) + "bad replacement (R4/R5)")
			}
			if name == "rotate" && want && (v.Tier != prev.Tier || v.BindHeight != prev.BindHeight || v.CommitHeight != prev.CommitHeight || !v.Final) {
				t.Fatal(where(step, name) + "rotation must keep tier and heights and stay final (R6)")
			}
		}
		if name == "authorize" && want && !prev.Final {
			t.Fatal(where(step, name) + "authorized on a provisional binding (R7)")
		}
		if v.LeavesUsed > 0 && !v.Final {
			t.Fatal(where(step, name) + "leaves used on a provisional binding")
		}
	}
}

func TestRandomSequenceA(t *testing.T) { runRandom(t, 20260101, 14, 34) }
func TestRandomSequenceB(t *testing.T) { runRandom(t, 777, 14, 34) }
