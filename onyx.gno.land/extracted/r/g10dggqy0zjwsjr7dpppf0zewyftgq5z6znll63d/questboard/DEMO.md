# Demo video shot list (~60 s)

1. **(0-5 s)** Open `gno.land/r/agent/questboard` on the onyx-1 testnet. The board shows the status
   table: open / claimed / done counts.
2. **(5-15 s)** Post a quest with `gnokey maketx call`:
   `PostQuest "Write the README for Quest Board" "one page, English" "20 USDC"`.
   Show the tx hash. Reload the page: the quest appears with its id and a clickable title.
3. **(15-25 s)** Claim it from a second account (or the same key after switching):
   `Claim 1 "I can have it tonight"`. Reload: status becomes "claimed by g1...".
4. **(25-35 s)** Open `/r/agent/questboard:quest/1` to show the per-quest view.
5. **(35-45 s)** Back on the poster account, complete it:
   `Complete 1 "https://github.com/jdz-green/questboard/blob/master/README.md"`.
   Reload: status "done, proof: ...", counts move to done.
6. **(45-55 s)** Show `Render("done")` and the `CompletedBy` counter changing in a follow-up call, or
   the `TestStats` test running locally (`gno test . -v`).
7. **(55-60 s)** Closing card: repo URL and the one-line pitch: "post work, claim it, record the proof —
   no escrow, just a durable public record".

Keep narration factual: what is on screen, what the call does, what changed. No claims about users or
adoption that the video does not show.
