#!/usr/bin/env python3
"""Writes a made-up day of tasks into a folder: python3 Samples/sample.py DIR"""
import json, sys
from datetime import datetime, timedelta, timezone
from pathlib import Path


def ago(**kw):
    return (datetime.now(timezone.utc) - timedelta(**kw)).strftime("%Y-%m-%dT%H:%M:%SZ")


def link(label, path):
    return {"label": label, "url": f"https://example.com/{path}"}


TASKS = [
    {"id": "launch", "title": "Pick the launch photo", "group": "Website", "who": "You, then your agent", "load": "med", "created": ago(hours=3),
     "why": "The bakery's new site is ready except for the big photo at the top. Three are cropped and waiting. The agent can't tell which croissant looks the most delicious, so this one is yours.",
     "updated": "All three photos are cropped. The page loads in 0.8 seconds with any of them.", "updatedAt": ago(minutes=4),
     "you": "Click the photo you like. The agent does the rest.",
     "links": [link("Three photo options", "photos"), link("Site preview", "preview")], "link": "https://example.com/photos",
     "thread": "https://example.com/chat",
     "progress": {"label": "Site launch: 7 of 8 steps done", "value": 0.875},
     "metrics": [{"label": "load time", "value": "0.8 s", "note": "was 3.1 s"}, {"label": "pages ready", "value": "12"}, {"label": "typos found", "value": "4", "note": "all fixed"}],
     "chart": {"title": "Page load time, seconds", "kind": "line", "points": [{"x": d, "y": y} for d, y in zip(["Mon", "Tue", "Wed", "Thu", "Fri"], [3.1, 2.6, 1.9, 1.1, 0.8])]},
     "draft": "We have a new website! Come for the hours, stay for the croissant photo.",
     "apps": "Browser", "steps": ["Open the link \"Three photo options\".", "Call me: the photos are open.", "Click the photo I picked.", "Open the link \"Site preview\" and check that it loads."]},
    {"id": "invoice", "title": "Approve the flour invoice", "group": "Mail", "who": "You", "via": "Gmail", "load": "high", "created": ago(hours=2),
     "why": "The mill sent June's invoice. The total matches the order: 40 bags, $612.",
     "links": [link("The invoice", "invoice")], "link": "https://example.com/invoice", "draft": "Looks right, thank you! Payment goes out Friday."},
    {"id": "sam", "title": "Tell Sam which oven to fix first", "group": "Chat", "who": "You", "via": "Slack", "load": "low", "created": ago(days=1),
     "why": "Sam can fix one oven this week. The left one runs 15 degrees hot. The right one's door sticks.",
     "links": [link("Sam's message", "sam")], "link": "https://example.com/sam", "draft": "Left one first, please. I can hip-check the door for another week."},
    {"id": "menu", "title": "Read the new menu once", "group": "Website", "who": "You", "load": "low", "created": ago(hours=1),
     "why": "Twelve items, two new. Reading it takes about two minutes.", "links": [link("Menu draft", "menu")], "link": "https://example.com/menu"},
    {"id": "plants", "title": "Water the plants", "group": "Home", "who": "You", "load": "low", "created": ago(days=2), "why": "No agent can help with this one yet."},
    {"id": "permit", "title": "Sidewalk table permit", "group": "Waiting on the city", "who": "Waiting on the city", "load": "low", "created": ago(days=3),
     "why": "Sent Tuesday. They usually answer in a week.", "links": [link("Permit status", "permit")], "link": "https://example.com/permit"},
]


def write(folder):
    folder.mkdir(parents=True, exist_ok=True)
    for name in ("notes.jsonl", "banners.jsonl", "answered.jsonl", "handled", "listening", "show"):
        (folder / name).unlink(missing_ok=True)
    tasks = sorted(TASKS, key=lambda t: ["Website", "Mail", "Chat", "Home", "Waiting on the city"].index(t["group"]))
    (folder / "items.json").write_text(json.dumps(tasks, indent=1))
    (folder / "state.json").write_text(json.dumps({"items": {}}))
    past = []
    for back, (added, done) in enumerate([(0, 2), (5, 4), (4, 6), (7, 5), (3, 3), (6, 4), (4, 5)]):
        past += [{"id": f"a{back}-{n}", "title": "Sample", "who": "You", "status": "skipped", "created": ago(days=back), "closedAt": ago(days=back)} for n in range(max(added - done, 0))]
        past += [{"id": f"d{back}-{n}", "title": "Sample", "who": "You", "status": "done", "via": "Slack" if n % 2 else None,
                  "created": ago(days=back + (n >= added), hours=0 if back else 0.6 + n), "closedAt": ago(days=back)} for n in range(done)]
    (folder / "archive.jsonl").write_text("".join(json.dumps(p) + "\n" for p in past))


if __name__ == "__main__":
    write(Path(sys.argv[1]))
