<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="The Altimeter icon: a dial with an orange needle on its way to a green check mark at zero">
</p>

<h1 align="center">Altimeter</h1>

<p align="center">
  <strong>Everyone has a to-do list. Your agents have this one too.</strong><br>
  A small see-through window that floats over your Mac,<br>
  shared live between you and whatever AI agents you run.
</p>

![An agent adds a task, asks which photo to use, waits for the answer, then checks the task off](docs/together.gif)

Yes, it's another to-do list. You have one, I have one, and there are four more in your App Store
history. Here's the excuse for this one: it isn't only yours. Your agents add tasks to it, fill in the ones
you typed badly, and tap you on the shoulder when they're stuck. You answer in the same window, and
they pick up where they left off.

## Why it's called Altimeter

It started as a list for Skydive, OpenAI's agent that sees your Mac's screen and does the clicking. I wanted
to hand it my whole day and go do something else. The trouble with jumping out of the plane is knowing
how far down you are.

A skydiver wears an altimeter on the wrist. You don't study it. You glance, and you know where you
stand. So the dial in the corner shows how much is still up there, and zero is a check mark.

![You press Skydive and the window hides. The agent opens the photos, comes back to ask, waits for your pick, and goes on](docs/skydive.gif)

1. Press **Skydive**. It copies every open task that has steps, plus the ground rules, and gets out of the way.
2. Paste that into Skydive and let go.
3. When it needs you, it opens the window and types `@me 1: the photos are open`. You get a chime and a
   red banner.
4. Do your part and click **Continue**. The window hides, and the dive goes on.

It works the same with anything that uses the screen, such as
[Freefall](https://github.com/walidboulanouar/freefall). Agents in a terminal get their own command, below.
And with no agent at all, it really is just another to-do list.

The ground rules tell the agent not to send, merge or delete anything. They're instructions, not a
parachute, so watch what it does. To use your own, put a `skydive-rules.txt` in the data folder.

## What it does

- **Agents add tasks, live.** `altimeter put` drops a task in with the context, links and a ready draft. It
  flashes, and a banner says where it came from.
- **Agents ask, and wait.** `altimeter call "Which photo?"` chimes, shows a red banner and holds the agent
  right there until you click **Continue**. Your note goes back with the answer.
- **You type three words.** If an agent is listening, the dot turns green and it turns your three words
  into a real task.
- **One thing at a time.** The task that matters now sits on top, with its buttons. Everything else waits
  underneath.
- **It stays out of the way.** It floats over every app and full-screen space. Slide it from clear to solid,
  drag it anywhere, and zoom with ⌘+ and ⌘-.
- **It's all files.** A folder of JSON on your Mac. No account, no server, no sync, no subscription.

## You type three words

![You type "order more flour", and a listening agent turns it into a task with the order already written](docs/add.gif)

## The whole story in one place

A task can hold progress, numbers, a chart, links, a draft to copy, a live page and the steps for Skydive.
Open tasks fan out on the left by group spine, and incoming banners stack cleanly inside the top bar.

![The spatial card deck with left-fanned Gmail and Slack banners above an expanded task card](docs/wide.png)

<p align="center">
  <img src="docs/details.png" width="390" alt="The spatial card deck with a task's details open and fanned group spines on the left">
  <img src="docs/stats.png" width="390" alt="The daily numbers: added, done, carried over, from apps, typical time, and a seven-day chart">
</p>

The bar-chart button shows how the week went. It counts what you did, not how you feel about it.

Everything in these pictures is made up. The window and the `altimeter` command are real. The desktop,
terminal, browser and skydiver around them are drawn. `Scripts/demo/record.sh` records them again.

## Build and install

Needs macOS 15 or later and Xcode or its Command Line Tools.

```bash
git clone https://github.com/StoneHub/altimeter.git
cd altimeter
Scripts/build.sh install
altimeter start
```

That builds the app, copies it to `~/Applications` and links `altimeter` into `~/.local/bin`, which needs to
be on your `PATH`. Keep the clone, because the link points into it.

To try it first with the bakery from the pictures, run `Scripts/build.sh demo`. It uses its own folder, so
your list stays yours.

## Give it to your agent

Any agent that can run a command can use it. Paste this into its instructions (`CLAUDE.md`,
`AGENTS.md`, or wherever yours looks):

```text
I keep a shared to-do window. Run `altimeter` for its commands.
When your work leaves me owing something (a decision, a review, a reply), add it
with `altimeter put`. When you need me right now, run `altimeter call "what you need"`
and wait. A task is never permission to send, merge or delete anything.
```

[AGENTS.md](AGENTS.md) has the full guide: every field, and how to listen for new tasks.

| Command | Does |
|---|---|
| `altimeter show` | Prints the list |
| `altimeter put < task.json` | Adds a task, or changes one with the same id |
| `altimeter call "TEXT" [ID]` | Asks you for something and waits for **Continue** |
| `altimeter banner SOURCE "TEXT" [ID]` | Shows a banner and flashes a task |
| `altimeter status ID done` | Closes a task |
| `altimeter wait` | Waits for something you typed, then prints it |
| `altimeter ack N` | Marks the first N of those as handled |
| `altimeter week` / `altimeter stats` | What got done since Monday / counts per day, as CSV |

The smallest task that works:

```bash
echo '{"id": "plants", "title": "Water the plants"}' | altimeter put
```

## Where things live

Everything is in `~/.altimeter`. Set `ALTIMETER_DIR` to use another folder.

| File | Holds |
|---|---|
| `items.json` | The list |
| `state.json` | Done, skipped, your notes and half-typed text |
| `notes.jsonl`, `handled` | What you typed, and how much of it an agent has dealt with |
| `banners.jsonl`, `answered.jsonl` | Every banner, and every **Continue** |
| `archive.jsonl` | Finished tasks, after `altimeter archive` |

The app makes no network requests of its own. A task with a `live` page loads that page, and links open
in your browser.

## Not done yet

- There's no signed download. You build it yourself.
- You can't edit a title in the window. Skip the task and type it again, or ask an agent.
- One Mac, one folder. It doesn't sync.
- Any program running as you can write to the folder, so treat a task's links like links in an email.

## Tests

```bash
python3 -m unittest discover Tests
```

## License

[MIT](LICENSE). An independent project, not made or endorsed by OpenAI. And please don't wear it on an actual skydive.
