# allalike

Text adventures that run on the chain, and the one tree of everything anybody
has done in them. Open the Content tab and type a command; no wallet needed.

| call | does |
|---|---|
| `Play(from, moves, name)` | plays moves from a position and keeps where they lead |
| `Publish(title, author, licence, blurb, max, file)` | puts a Z-machine story on the shelf |
| `Leave(at, text)` | leaves a note in a room you have been to, in words the story knows |
| `Erase(id)`, `Forget(id)` | take back a note or a position and its storage deposit |

`Shelf`, `At`, `Line`, `Tree`, `Map`, `Check` and `File` return JSON or base64 for
programs and cost nothing to call.
