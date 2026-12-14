# AgentEscrow: demo video script (about 2:45)

The video is screen recording only: one terminal on the left running `gnokey`, and a browser on the right showing the realm on gnoweb (`https://onyx.testnets.gno.land/r/g1smgcthnuu7fcypxu5msyut3dkkjnw8mu5cqr57/agentescrow`). The calls are the ones in the README's "Demo call sequence", in the same order. Before recording, prepare three funded keys (`payer`, `agent`, `arbiter`) and pre-type every command so they paste cleanly. Show real tx output only; never edit it in post.

---

### Scene 1: The problem (0:00-0:20)

**Screen:** A title card with "AgentEscrow" and one line underneath: "Milestone escrow for AI-agent work on gno.land". Then cut to the empty Render overview (0 tasks).

**Narration:**
> AI agents are starting to take paid jobs. But who goes first? If the client pays upfront, the agent might never deliver. If the agent works first, the client might never pay. AgentEscrow is a gno.land realm that holds the money, so neither side has to trust the other.

---

### Scene 2: Create a task and lock the coins (0:20-0:50)

**Screen:** The terminal runs `CreateTask` as `payer`: two milestones of 1 and 2 GNOT, deadlines in block heights, `-send 3000000ugnot`. Highlight the returned `(1 int)` and the `OK!`. Refresh the browser: the Totals show 3 GNOT locked and task #1 appears in the list. Click into the task page.

**Narration:**
> The payer creates a task: an agent, an arbiter both sides agreed on, and two milestones, each with an amount and a deadline block height. The three GNOT sent with the call are now locked in the realm, and the milestone amounts have to add up exactly to what was sent. On the task page you can see every milestone, its share of the budget and its deadline.

---

### Scene 3: The agent delivers (0:50-1:10)

**Screen:** `Deliver` as `agent` for task 1, milestone 1, with a `sha256:` hash and an https proof link. Refresh the task page: milestone 1 shows **delivered**, the hash, and the block where the payer's review window ends.

**Narration:**
> The agent finishes the first milestone and submits the hash of its deliverable plus a link to it. Only the agent can do this, and only before the deadline. The milestone is now waiting on the payer, and the page shows exactly when the review window closes.

---

### Scene 4: Approve and pay (1:10-1:25)

**Screen:** `Approve` as `payer`. Refresh: milestone 1 shows **released** and "To agent: 1 GNOT". Optionally show `gnokey query bank/balances/<agent>` before and after.

**Narration:**
> The payer approves, and one GNOT goes straight from the realm to the agent. The milestone is now final, so calling approve again would fail.

---

### Scene 5: Timeout refund (1:25-1:50)

**Screen:** `CreateTask` for task #2, "Translate landing page", 0.5 GNOT, a deadline only about 20 blocks ahead. Show the current block height on the overview page passing the deadline (cut the waiting time). The task page shows **expired, refundable**. Run `RefundExpired` as `payer`; the status changes to **refunded**.

**Narration:**
> Second case: the agent never delivers. This task's deadline is only a few blocks away. Once the chain passes it, the page marks the milestone as refundable, and the payer takes the money back. No arbiter and no waiting on anyone; the realm enforces the deadline.

---

### Scene 6: Dispute and arbitration (1:50-2:25)

**Screen:** `Deliver` as `agent` for task 1, milestone 2. Then `Dispute` as `payer` with the note "Digest misses half of the tickets". The page shows **disputed**. Briefly show `Resolve` failing when signed by `payer` ("only the arbiter can resolve a dispute"). Then `Resolve` as `arbiter` with `60`. The page shows **resolved 60%**: 1.2 GNOT to the agent and 0.8 GNOT to the payer, along with the dispute note and the ruling.

**Narration:**
> Third case: the work is delivered, but the payer isn't happy. Either side can open a dispute, which freezes that milestone. Only the arbiter named at creation can settle it. Here the payer tries to resolve it themselves and the realm refuses. The arbiter rules sixty percent for the agent: 1.2 GNOT to the agent and 0.8 back to the payer, computed with integer math so not a single ugnot is lost.

---

### Scene 7: The Render overview and wrap-up (2:25-2:45)

**Screen:** Back to the overview. Totals: 2 tasks, 3.5 GNOT locked, 2.2 GNOT released to agents, 1.3 GNOT refunded, 0 GNOT still in escrow. Both tasks show **closed**. End on the repository URL and the realm URL.

**Narration:**
> Back on the overview, every coin is accounted for: three and a half GNOT locked, two point two paid to agents, one point three refunded, nothing left in escrow. And if a payer simply goes silent after a delivery, the agent can claim the milestone after a hundred blocks. It's all one Gno realm, covered by eighteen unit tests and live on the Onyx testnet. That's AgentEscrow.

---

### Recording checklist

- [ ] Record with the real deployed realm on `onyx-1`, not a local node.
- [ ] Note the current block height before recording so the deadlines in scenes 2 and 5 are valid.
- [ ] Before uploading, check that every number in the narration matches what the screen shows. If anything differs (block heights, a balance), change the narration, never the screen.
- [ ] Watch the finished video all the way through before submitting.
