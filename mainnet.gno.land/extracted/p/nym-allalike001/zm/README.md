# zm

A Z-machine: the virtual machine Infocom designed in 1979 so that one copy of
Zork could run on every home computer. This one runs story files of versions
3, 4, 5, 7 and 8, unmodified.

    m, err := zm.New(story, 1) // the story file and a seed for its dice
    m.Run(zm.Turn)             // play to the first prompt
    m.Output()                 // "ZORK I: The Great Underground Empire ..."
    m.Line("open mailbox")
    m.Run(zm.Turn)
    saved := m.Save()          // about 500 bytes; Restore continues from it

- **No chain imports.** Keep the machine in memory, or keep what `Save`
  returns in your realm. The files also compile with the Go toolchain.
- **Bounded.** `Run` takes a budget of jumps and calls, so a story that loops
  forever comes back with status `Budget`. Illegal code comes back as `Failed`.
- **Deterministic.** The random generator is Frotz's. `dfrotz -s <seed>` plays
  the same game word for word.
- **Cost.** A turn of Zork I is about 30 to 40 million gas.

It passes the CZECH and Praxix conformance suites. It does not do sound,
colours, text styles, graphics, timed input or version 6, and ignores them
where a story asks.
