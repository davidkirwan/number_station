# number_station

Ruby gem for a number station. The host has no Ruby. The Makefile runs the
Fedora image `localhost/number-station-dev:latest`. `make test` runs the
suite. `make mcp` serves Streamable HTTP at `http://127.0.0.1:7777/mcp` and
binds `0.0.0.0` inside the container. `README.asciidoc` is the operator guide.

Do not commit, push, tag, or run `make release` unless the user asked. Do not
bump `NumberStation::VERSION` or edit `CHANGELOG.asciidoc` unless the user
asked for a release. New Ruby files use the GPL header already at the top of
`lib/number_station/version.rb`. Leave that header's URL as it is. `AGENTS.md`
stays out of the gem. `number_station.gemspec` lists the shipped files.

## The live station

`~/number_station` is mounted at `/station`. Tool results use the `/station`
path. The same files are under `~/number_station` on the host.

Do not issue a book, encrypt, decrypt, export, or create or activate an agent
unless the user asked for that operation. Do not read, print, or write page
keys or handler codewords. `encrypt` and `decrypt` take the sender book. The
`.agent.json` file is the agent's copy, and using it at the station spends
the agent's page. `encrypt_for_agent` and `decrypt_from_agent` are the
direction tools.

Tests set `NUMBER_STATION_HOME` to a temporary directory. A test must not
read or write `~/number_station`.

Podman bind mounts use `:z`. Do not mount the home directory itself. After a
repo mount, `restorecon -RF` the checkout. Do not restore the station
directory while `make mcp` is running. If port 7777 is already listening, use
that server. Do not stop a server the user started unless they asked.

## Who does the work

The primary session is the dispatcher. A subagent starts with an empty
conversation and the full context window. Reading the tree, writing the code,
and fixing failures in the primary session fills that window and leaves no
room to finish.

If you are `build` or `plan`:

- A one-line change you can already point at may be done here.
- Anything else is split first. Do not start implementing while you are
  still deciding the split.
- Do not read whole files into this session to get oriented. Launch
  `explore` with the question. It searches and reads. It does not edit.
- Launch `general` for each chunk that changes files. One chunk is one file,
  or one function and its test. Chunks that touch different files may launch
  together. Chunks that share a file run one after the other.
- The `subagent` tool takes an agent id, a short description, and a prompt.
  The child does not see this conversation. The prompt must carry the goal,
  the files it may change, the files it must leave alone, and the command
  that shows the chunk is done. Point at paths. Do not paste file contents
  the child can read itself.
- The call returns immediately. Wait for the child's report. Do not redo its
  work while it runs, and do not launch a second child on the same files.
- Use the session model. Do not assign a different model. This machine's
  llama-server keeps one GGUF loaded, and a switch unloads the parent.
- When the reports are in, run the check yourself if it is a single command.
  `make test` is that command. If it fails, hand the failure and the command
  output to a new `general` child. Do not debug a long failure in this session.

If you were started by the `subagent` tool:

- Do the prompt you were given. Do not launch subagents. A child cannot
  start another child, and this file is already in your context.
- Do not widen the chunk. If the prompt is wrong or blocked, say so and stop.
