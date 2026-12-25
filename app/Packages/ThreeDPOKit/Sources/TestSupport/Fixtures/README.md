# Fixtures

Recordings and other files that tests read, found through `Fixtures` in `TestSupport`.

```
sessions/<name>/             scripted sessions, played back by ScriptedAgent
raw/<agent>/<case>.jsonl      what the agent wrote, line for line; read only by the adapter tests in AgentKit
raw/<agent>/<case>.sent.jsonl what the host wrote to the agent during that case
```

The scripted-session format is described at the top of `ScriptedSession.swift`.

## Where the recordings come from

One live session with each agent, recorded on 24 December 2026 with `claude` 2.1.352 (model
`claude-sonnet-5-5`) and `codex app-server` from codex-cli 0.180.0 (model `gpt-6.3-astra`). Each
session ran in a scratch working folder set up like a design's own: `printer.toml`, the agent
instructions and an empty design called `block`. The agents reached build and slice only through
the tools named in `Core.AgentTools`, offered by a small tool server that ran the repository's own
`3dpo build` and `3dpo slice` in that folder. Half-way through each session the recording harness
exited and started again, and the agent was resumed.

Paths are as the agents saw them, moved to made-up places so that they mean the same on any Mac:

| In a recording | What it was |
| --- | --- |
| `/recording/claude/work`, `/recording/codex/work` | the working folder, which an adapter shows as `./` |
| `/recording/codex/home` | the separate `CODEX_HOME` Codex ran with |
| `/recording/harness`, `/recording/repo` | the recording harness and this repository |
| `~` | the home folder |

## Raw streams

A case is one start-up or one turn. `<case>.jsonl` holds every line the agent wrote, in order and
unaltered apart from scrubbing. `<case>.sent.jsonl` holds what the host wrote, one message per line
as `{"after": N, "sent": {…}}`, where `N` is how many of the agent's lines had arrived when the
message went out. Cases are listed in the order they were recorded; the session carries on from
one to the next.

### Claude

| Case | What happens |
| --- | --- |
| `start` | The process starts and answers `initialize`. |
| `build` | A full turn: reads the part, writes it, calls `3dpo_build`, looks at the preview, reports. |
| `shell-read-only`, `shell-read-only-2` | Shell commands that only read (`ls`, `wc`). Claude runs them without asking. |
| `cancel` | Stopped while `3dpo_slice` is running. The tool result is an error and the turn ends as `error_during_execution`. |
| `after-cancel` | An ordinary turn straight after the cancel: the session is still usable. |
| `follow-up` | "Make the hole 8 mm": an edit, a build and a report. |
| `resume-start` | A new process started with `--resume` and the session id from `build`. |
| `resume` | A question answered from the earlier turns, with the same session id. |
| `permission-allowed` | Claude asks to run `python3 -c …`; the host allows it and the command runs. |
| `permission-refused` | The same request refused. The tool result is an error carrying the host's message; Claude says it did not run the command and the turn ends normally. |
| `cancel-permission` | Stopped while a request is waiting. Claude withdraws the request with `control_cancel_request`. |

### Codex

| Case | What happens |
| --- | --- |
| `start` | `initialize`, then `thread/start` with the tool server passed in `config`. |
| `build` | A full turn. Codex asks before it calls `3dpo_build`, as an `mcpServer/elicitation/request`; the host accepts. |
| `shell-in-sandbox` | A shell command inside the working folder. Codex runs it without asking. |
| `permission-allowed` | A command that writes outside the working folder: `item/commandExecution/requestApproval`, answered `accept`. |
| `permission-refused` | The same request answered `decline`, which is not among the decisions Codex offers. It is accepted: the command ends as `declined`, Codex says so and the turn completes. |
| `tool-refused` | The request to call `3dpo_slice` answered `decline`. The call ends as `failed` with "user rejected MCP tool call" and the turn completes. |
| `cancel` | `turn/interrupt` while `3dpo_slice` is running. The turn ends as `interrupted`; no `item/completed` arrives for the tool call. |
| `cancel-permission` | `turn/interrupt` while a command request is waiting. The command ends as `declined`, and `serverRequest/resolved` arrives after `turn/completed`. |
| `follow-up` | "Make the hole 8 mm": an edit, a build and a report. |
| `resume-start` | A new process: `thread/resume` with the thread id from `start`. The reply carries the earlier turns, and the token totals so far follow. |
| `resume` | A question answered from the earlier turns. |
| `resume-build` | A build after the restart: the tools still work. |
| `tool-allowed-for-session` | The request for `3dpo_build` accepted with `"_meta": {"persist": "session"}`. The second build in the same turn is not asked about. |
| `tool-allowed-always` | The request for `3dpo_slice` accepted with `"persist": "always"`, then a slice to its end. |

## Scripted sessions

Made from the same recordings, by the event mapping the adapters in AgentKit use. For each agent:

| Session | Turns |
| --- | --- |
| `block-<agent>` | Makes the block, then widens the hole, then answers a question without touching the part. |
| `block-<agent>-resumed` | The first turn after the app has restarted: the session starts again under the same id. |
| `block-<agent>-permissions` | Asks to run a shell command twice; the first was allowed, the second refused. |
| `block-<agent>-cancel` | Stopped while slicing, and stopped while a permission request was waiting. Claude's has an ordinary turn between the two. |

One pair was written by hand, because no agent has been sent pins in a recording yet:

| Session | Turns |
| --- | --- |
| `block-<agent>-pins` | Makes a plain block, then answers the three pins of `PinFixtures`: does two and asks about the third. It shows what the app does with such a request, and says nothing about what a live agent would make of it. |

Things a scripted session shows that are the adapter's doing rather than the agent's:

- Paths under the working folder begin `./`.
- A second message in one turn begins with a blank line, so that messages do not run together.
- Codex's items are given Claude's tool names: a command is `Bash`, a file change `Edit`, a look at
  an image `Read`, and a call to one of the app's tools `mcp__3dpo__…`.
- Codex's requests to call the app's own tools are answered by the adapter, so they do not appear
  as permission events.
- A tool still running when a turn is stopped gets a `toolFinished` that says it failed, and a
  request still waiting gets a `permissionWithdrawn`, whether or not the agent said so itself.
- `turnFinished` holds the turn's own figures. Claude gives a turn's cost beside its running
  total, which carries on across a restart; Codex gives tokens for each model call, which are
  added up, and no cost.

## Recording a session the app starts

The recordings here were made by a harness of their own. To see what an agent does when the app
is the one that starts it, set `THREEDPO_AGENT_TRAFFIC` to a folder outside any repository before
the app, or anything else that uses `LiveAgentLauncher`, is started. Each agent session then
writes one file there: every line that passes either way, with the time and who sent it, and how
the agent was started. It is refused for a folder inside a checkout, because what it holds is
unscrubbed. `TrafficLog` in AgentKit says what the file looks like.

## Meshes

`meshes/` holds the toolkit's own `part.pkvm` of the small designs in several colours that its tests
build, `DOT`, `NAME_TAG` and `POST` in `tests/coloured_designs.py`. The header's `source`, which is a path, has
been replaced by the design's name.

## Scrubbing

Every recording goes through `scripts/redact_recording.py` before it is committed: no home-folder
paths, account names, email addresses, user or organisation ids, plan names or tokens, and none of
the lists of the owner's own skills, commands, plugins, agents and tool servers that an agent
prints when it starts, which are replaced by a count. Image data and the opaque signatures on
thinking blocks are replaced by their length. `python3 scripts/redact_recording.py --check` on this
folder, and `FixturePrivacyTests` in `Tests/AgentKitTests`, fail if any of that comes back. A search
only finds what it was told to look for, so read a new recording as well.

Nothing here comes from MakerWorld or any other model site; a test that needs a mesh or a project
file generates one.
