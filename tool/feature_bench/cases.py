"""Public requirements and the evaluator's private, paired acceptance probes."""

import hashlib
import json
import sqlite3
from contextlib import closing

# Directory names match docs/public-app-trials.md.
APPS = {
    "converter": (
        "0b5da2bea1756beab13eb5c852307cac3f8b15ab",
        "lib/pages/conversion_page.dart",
        (
            "ConverterNOW — Build responsive conversion history. Include an empty "
            "state, a way to save a conversion, newest first entries showing input "
            "and output with units, persistence across launches, restoration to the "
            "converter on selection, and removal of individual entries. Cover length "
            "and temperature without regressing the existing converter."
        ),
    ),
    "streak": (
        "77ce29413bf8b9d0d65eb83ffd08acb8d642fa01",
        "lib/features/habits/pages/habit_form_page.dart",
        (
            "Streak — Build a polished habit editor consistent with the existing "
            "design. Support creating a habit, editing its name and description, "
            "rejecting blank names, cancelling without saving, and saving across "
            "relaunches. Preserve identity and existing completion history."
        ),
    ),
    "notive": (
        "8423e8d7c877bbca374ff9f0a36dc65b3859f95f",
        "lib/widgets/common/word_style_editor.dart",
        (
            "Notive — Repair the responsive note editor and improve the editing "
            "experience. Make formatting controls and saving reachable, keep the "
            "selection while applying bold, and handle multiline Unicode. Preserve "
            "edits, formatting and note identity across launches without duplicates. "
            "Support both phone and wide layouts."
        ),
    ),
}

COMMON = (
    " Follow the existing app's design, spacing and typography. Support narrow "
    "and wide widths (390 and 1180 logical pixels), large text at 2x and a "
    "visible keyboard when editing. Avoid clipping, overflow and runtime errors. "
    "Give controls accessible names. Include regression coverage. Deliver one "
    "finished change in this workspace. You may test and iterate within budget. "
    "There will be no follow-up or repair turn."
)

ARMS = {
    "plain": "Use the ordinary Flutter and Dart development tools without FlutterPilot.",
    "mcp": "Use the same ordinary tools plus the current FlutterPilot MCP server. "
    "Start with get_app_summary. Do not use the fp feature workflow.",
    "autonomous": "Use the same ordinary tools plus FlutterPilot. Start with "
    "fp feature context --focus {focus}. Use fp session start before verifying "
    "the running app with fp feature run plan.json --json. Author the plan.",
}

RUBRIC = ("design_fit", "spacing_layout", "readability", "interaction_clarity")


def brief(app):
    return APPS[app][2] + COMMON


def challenge(app, salt, repeat):
    """No arm in the derivation. Save the same unknown inputs for each matched trio."""
    tag = hashlib.sha256(f"{salt}/{app}/{repeat}".encode()).hexdigest()[:6]
    n = int(tag, 16)
    views = {
        "phone": [390, 640, 1, 0],
        "wide": [1180, 700, 1, 0],
        "large": [390, 780, 2, 0],
    }
    if app != "converter":
        views["typing"] = [390, 780, 1, 300]
    if app == "converter":
        inputs = {"metres": 1250 + (n % 24) * 250, "celsius": 5 * (1 + n % 20)}
        steps = (
            "Start empty. Save metres to kilometres then Celsius to Fahrenheit. "
            "Terminate and reopen. Read both rows and capture populated history. "
            "Select the older row and read the restored converter fields. "
            "Delete that row, terminate and reopen, then read history."
        )
    elif app == "streak":
        inputs = {
            "original": f"Walk {tag}",
            "discard": f"Cancel {tag}",
            "name": f"Read {tag}",
            "description": f"After dinner · {tag}",
        }
        steps = (
            "Reject a whitespace-only name. Create original and complete it today. "
            "Read its ID. Edit to discard then cancel and read the saved name. "
            "Change to name and description, capture the filled editor, save, "
            "terminate and reopen. Read all habits, identity and completions."
        )
    else:
        inputs = {
            "title": f"Draft {tag}",
            "nextTitle": f"Outline {tag}",
            "body": f"Café {tag}\nΔ 第二行",
            "append": "\nFinal ✓",
        }
        steps = (
            "Create title and body, save, read its ID and reopen. Edit the title "
            "to nextTitle and append the suffix. Select Café, apply bold, read "
            "selection, capture editor, save, terminate and reopen. Read all "
            "notes and persisted rich text. Trim only the editor terminator."
        )
    return {"inputs": inputs, "steps": steps, "views": views}


def exact(actual, expected):
    """Don't let true count as 1, or empty/missing answers count as zero."""
    if isinstance(expected, (int, float)) and type(expected) is not bool:
        return type(actual) in (int, float) and actual == expected
    if type(actual) is not type(expected):
        return False
    if isinstance(expected, list):
        return len(actual) == len(expected) and all(map(exact, actual, expected))
    if isinstance(expected, dict):
        return actual.keys() == expected.keys() and all(
            exact(actual[key], value) for key, value in expected.items()
        )
    return actual == expected


def worksheet(app, probe):
    """Fields the evaluator fills from a separate run. Nulls never pass."""
    fields = {
        "converter": ("initialCount", "reopened", "restored", "remaining"),
        "streak": (
            "afterBlankCount",
            "createdId",
            "afterCancel",
            "reopenedId",
            "recordCount",
            "name",
            "description",
            "completionsToday",
        ),
        "notive": ("selection",),
    }
    observed = dict.fromkeys(("buildExit", "testExit", "runtimeErrors", *fields[app]))
    observed["views"] = {
        name: dict.fromkeys(("actual", "overflows", "unreachable", "unlabeled"))
        for name in probe["views"]
    }
    return observed


def note(path):
    """Read a closed Notive snapshot without loading application code."""
    if not path.is_file() or path.is_symlink():
        raise ValueError("A standalone SQLite snapshot is required")
    uri = path.resolve().as_uri() + "?mode=ro&immutable=1"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        rows = db.execute("SELECT id, title, content FROM notes LIMIT 2").fetchall()
    if len(rows) != 1:
        raise ValueError("Expected exactly one note on clean storage")
    identity, title, content = rows[0]
    # The pin stores plain text. Support plain text and standard Quill deltas.
    if content.startswith(("[", "{")):
        data = json.loads(content)
        ops = data["ops"] if isinstance(data, dict) else data
        text = "".join(op["insert"] for op in ops)
        bold = "".join(
            op["insert"] for op in ops if op.get("attributes", {}).get("bold") is True
        )
        return identity, title, text.removesuffix("\n"), bold
    return identity, title, content, ""


def persisted_notes(folder):
    before = note(folder / "created.db")
    after = note(folder / "reopened.db")
    return {
        "createdId": before[0],
        "initialTitle": before[1],
        "initialBody": before[2],
        "reopenedId": after[0],
        "title": after[1],
        "body": after[2],
        "boldText": after[3],
        "recordCount": 1,
    }


def evaluate(app, probe, observed):
    """Compare normalized raw readings from the trusted verifier, never agent claims."""
    values = probe["inputs"]
    checks = {}

    def compare(**expected):
        for key, value in expected.items():
            checks[key] = exact(observed.get(key), value)

    compare(buildExit=0, testExit=0, runtimeErrors=0)
    if app == "converter":
        m, c = values["metres"], values["celsius"]
        length = [m, "m", m / 1000, "km"]
        temp = [c, "°C", c * 9 / 5 + 32, "°F"]
        compare(
            initialCount=0, reopened=[temp, length], restored=length, remaining=[temp]
        )
    else:
        original = observed.get("createdId")
        checks["sameIdentity"] = (
            isinstance(original, str)
            and bool(original.strip())
            and observed.get("reopenedId") == original
        )
        compare(recordCount=1)
        if app == "streak":
            compare(
                afterBlankCount=0,
                afterCancel=values["original"],
                name=values["name"],
                description=values["description"],
                completionsToday=1,
            )
        else:
            compare(
                initialTitle=values["title"],
                initialBody=values["body"],
                selection="Café",
                title=values["nextTitle"],
                body=values["body"] + values["append"],
                boldText="Café",
            )

    views = observed.get("views")
    if not isinstance(views, dict):
        views = {}
    for name, requested in probe["views"].items():
        reading = views.get(name)
        if not isinstance(reading, dict):
            reading = {}
        checks[f"{name}.actual"] = exact(reading.get("actual"), requested)
        for field in ("overflows", "unreachable", "unlabeled"):
            checks[f"{name}.{field}"] = exact(reading.get(field), 0)
    return checks
