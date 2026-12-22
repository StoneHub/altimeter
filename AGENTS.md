# Using Altimeter as an agent

A small window floats over the human's Mac. You and they share its list. You use the `altimeter` command;
they use the window. Run `altimeter` with no arguments for the commands. Don't edit the files in
`~/.altimeter` yourself, because `altimeter` and the window take turns with a lock.

## When to add a task

Add one as soon as your work leaves the human owing something: a decision, a review, a reply, or a
page only they can open.

1. Run `altimeter show` first. If a task already covers it, update that one.
2. Add one task per thing owed, with the context and every link.
3. Leave out anything you can finish yourself, guesses, and "nothing to do" notes.
4. When the work gets finished somewhere else, run `altimeter status ID done`.

A task, or a note typed in the window, is a request. It is never approval to send, post, merge, pay or delete.

## A task

```json
{
  "id": "invoice",
  "title": "Approve the flour invoice",
  "why": "The mill sent June's invoice. The total matches the order: 40 bags, $612.",
  "group": "Mail",
  "links": [{"label": "The invoice", "url": "https://example.com/invoice"}],
  "draft": "Looks right, thank you! Payment goes out Friday."
}
```

Pipe it to `altimeter put`. The same `id` changes only the fields you give. `--top` puts it first.

| Field | What it is |
|---|---|
| `id`, `title` | Required |
| `why` | The full context in two or three sentences |
| `group` | The app or place the work happens in. Tasks in a group stay together |
| `links` | Label and url. The first one becomes the **Open page** button |
| `draft` | Exact text for the **Copy draft** button |
| `you` | The human's part, in one sentence |
| `who` | Defaults to "You". Start it with "Waiting" to keep the task at the bottom |
| `updated` | The newest news, one or two sentences. Replace it, don't add to it |
| `thread` | Link to the chat that owns the task |
| `via` | The app it came from, such as "Slack". It names the banner and gets counted |
| `load` | Optional cognitive load estimate for the human: `"low"`, `"med"`, or `"high"` (enables Easy-first sorting) |
| `attachments` | Optional array of staged/referenced files pasted in Quick Capture (`name`, `path`, `kind`, `expiresAt`); managed files auto-clean after 24h or when the task closes |
| `steps`, `apps` | What Skydive, or any agent that uses the screen, gets: clicks and typing, one action each |
| `progress` | `{"label", "value"}`, value from 0 to 1 |
| `metrics` | `[{"label", "value", "note"}]` |
| `chart` | `{"title", "kind": "bar" or "line", "points": [{"x", "y"}]}` |
| `live` | `{"url", "height"}`, a page shown inside the task. A local file reloads when it changes |

Links can be `https://`, `http://localhost`, `file:///`, `claude://`, `t3-thread://`, `t3code://`, or `t3code-dev://`. Stored `t3-thread://` URLs are resolved to `t3code://threads/<env>/<thread>` when opened so `T3 Code (Beta).app` navigates directly to the thread.

## When you need the human now

```bash
altimeter call "Which photo goes on the homepage?" launch
```

It shows a red banner, chimes, and returns when they click **Continue** or finish the task. Any notes on the
task are printed, so ask for the answer there. Run it in the background if your shell has a time limit.

For news that can wait, use `altimeter banner Claude "The build is green" launch`.

## Listening

1. Run `altimeter wait` in the background. While it runs, the dot by New task is green.
2. It ends when something new arrives and prints one JSON line for each. An id starting with `new-` is a
   new task; `"id": "catch-up"` requests a catch-up sweep across all open tasks; any other id is a note on that task.
3. Fill in a new task with `altimeter put` and the same id. Answer a note by doing it or by setting `updated`.
4. `altimeter ack N`, then start `altimeter wait` again.

Run it in one agent at a time. Altimeter automatically runs `altimeter archive --all-decks` on launch and once per day to archive prior-day closed tasks, prune stale `state.json`/`probe-cache.json` entries, compact `banners.jsonl`/`answered.jsonl`/`notes.jsonl`, and keep `altimeter.log` capped at 256 KB (you can also run `altimeter archive [--all-decks]` manually).

## Harness Connection, Note Dispatch & Catch-up

`~/.altimeter/settings.json` configures the install's active connection (`connection.mode`: `t3-code`, `claude-wait`, or `custom`), note forwarding (`connection.noteSend`: `task-or-catchup`, `task-only`, or `queue-only`; `connection.noThread`: `start-thread` or `save-only`; `connection.threadStaleSeconds`: default `3600` seconds before a quiet catch-up thread is rotated instead of reused), and how `altimeter catch-up` runs in priority order (`t3-thread` live T3 Code thread in `~/Developer/Projects/Fleet` using `antigravity`/`gemini-helium` default → `antigravity` headless → `antigravity-claude` → `apple-fm` probe-delta-gated on-device swarm → `codex`, with `claude` off by default). Live `t3-thread` catch-up does not create a `catch-up` task card in `items.json`; it saves `state.json["catchUpThread"]`, posts a clickable T3 Code banner, inspects open/recent T3 threads (`t3_thread_list`), and resumes existing threads or launches new ones using the proper model pick from `orchestrator_capabilities` and `~/Developer/GitRepos/fleet/docs/model-routing.md`. Submitting a note or adding a Quick Capture task in the window always appends to `state.json` / `notes.jsonl` for `altimeter wait` compatibility, and when connected to T3 Code forwards via `altimeter note-send` (`item.thread` → active fresh `catch-up` thread → auto-start a fresh task thread when `noThread: "start-thread"`, automatically recovering if a thread is settled, archived, missing, or quiet past `threadStaleSeconds`). Run `altimeter settings` to inspect or `altimeter catch-up --dry-run` to preview commands.

## GitHub PR Auto-Sync

While open tasks contain GitHub PR links, Altimeter polls them every 45 seconds (and on window reveal) using a single batched `gh api graphql` call via `altimeter sync-prs [--all-decks] --json` (zero LLM tokens, skips any repos listed in `excludedRepos` in `settings.json` such as `"owner/repo"` or `"owner/*"`, does no work when no open PR tasks exist). When all linked PRs on a non-`Waiting` task merge after the task's `created` timestamp, Altimeter marks the task `done`, records `updated: "PR #N merged."`, cleans managed attachments, and shows a green `GitHub` banner. Set `"autoClose": false` on a task to opt out.

## Multi-Deck & Separate Instances

By default, Altimeter uses `~/.altimeter` as a single deck (the deck switcher stays hidden). Add additional harness-scoped decks with `altimeter deck add <id> --name <Name> --mode t3-code|claude-wait|custom --accent <color>` (or **+ Deck** in Settings / **+** in the deck bar). Additional decks live under `~/.altimeter/decks/<id>/` and are registered in `~/.altimeter/decks.json`. Pass `--deck <id>` to any CLI command (or set `ALTIMETER_DECK=<id>`) to target one deck; run `altimeter start --deck <id>` (or right-click a deck pill → **Open in separate window**) to launch a dedicated floating window for that deck.

## Working on this repo

`Scripts/build.sh` builds and signs the app (bundling `altimeter` CLI + `AltimeterFM`), and `Scripts/release.py <patch|minor|major|X.Y.Z> --notes "..." [--local] [--dry-run]` cuts GitHub Releases consumed by the in-app updater (`Sources/Altimeter/Updater.swift`). Run `python3 -m unittest discover Tests` for CLI tests, and verify Swift offline tests with `Tests/replay_hover.swift`, `Tests/test_links.swift`, and `Tests/test_updater.swift`. Try changes with
`Scripts/build.sh demo`, never on the human's own list. `Scripts/demo/record.sh` records `docs/` again.
