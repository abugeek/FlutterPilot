"""Blind review export and conservative, fixed-denominator reporting."""

from collections import Counter
from math import ceil
from statistics import mean, median

from cases import APPS, ARMS, RUBRIC, brief, challenge
from workspace import read, require, snapshot, write


def load_result(path):
    return read(path) if path.is_file() else {}


def evidence_for(out, row):
    trial = out / "trials" / row["id"]
    result = load_result(trial / "check.json")
    if "evidence" in result:
        require(
            result["evidence"] == snapshot(trial / "evidence"),
            f"Evidence changed for {row['id']}",
        )
    return trial, result


def review(out, study, dest):
    require(not dest.is_relative_to(out), "Export the blind packet outside the study")
    dest.mkdir(parents=True)
    forms = {}
    for row in sorted(study["assignments"], key=lambda r: r["blind"]):
        trial, result = evidence_for(out, row)
        screens = challenge(row["app"], study["salt"], row["repeat"])["views"]
        if not all(result.get("checks", {}).get(k + ".png") for k in screens):
            continue
        key = row["blind"]
        folder = dest / key
        folder.mkdir()
        for name in screens:
            file = name + ".png"
            (folder / file).write_bytes((trial / "evidence" / file).read_bytes())
        write(folder / "brief.json", {"task": brief(row["app"]), "views": screens})
        forms[key] = {"scores": dict.fromkeys(RUBRIC), "notes": ""}
    write(dest / "ratings.json", forms)
    return {"exported": len(forms), "assigned": len(study["assignments"])}


def ratings_for(path, study):
    if not path:
        return {}
    ratings = read(path)
    keys = {r["blind"] for r in study["assignments"]}
    require(isinstance(ratings, dict) and ratings.keys() <= keys, "Unknown review ID")
    complete = {}
    for key, form in ratings.items():
        scores = form["scores"]
        require(set(scores) == set(RUBRIC), f"Missing or unknown dimensions for {key}")
        if all(v is None for v in scores.values()):
            continue
        require(
            all(type(v) is int and 1 <= v <= 5 for v in scores.values()),
            f"Rate each dimension 1–5 for {key}",
        )
        require(
            isinstance(form["notes"], str) and form["notes"].strip(),
            f"Review rationale required for {key}",
        )
        complete[key] = scores
    return complete


def assess(out, study, row, ratings):
    trial, check = evidence_for(out, row)
    run = load_result(trial / "run.json")
    scores = ratings.get(row["blind"])
    if scores:
        views = challenge(row["app"], study["salt"], row["repeat"])["views"]
        require(
            all(check.get("checks", {}).get(k + ".png") for k in views),
            "Cannot rate a trial with missing captures",
        )
    reasons = []
    if not trial.exists():
        reasons.append("pending")
    elif not run:
        reasons.append("interrupted")
    else:
        if run["status"] != "submitted":
            reasons.append(run["status"])
        if run["tokens"] is None:
            reasons.append("unknown_usage")
        elif run["tokens"] > study["budget"]["tokens"]:
            reasons.append("over_tokens")
        if run["ms"] > study["budget"]["seconds"] * 1000:
            reasons.append("over_time")
        if run["humanCorrections"] is None:
            reasons.append("unknown_corrections")
        elif run["humanCorrections"]:
            reasons.append("human_correction")
        if run["status"] == "submitted":
            calls, runs = run["mcpCalls"], run["featureRuns"]
            if calls is None or runs is None:
                reasons.append("unknown_arm_usage")
            elif not {
                "plain": calls == 0 and runs == 0,
                "mcp": calls > 0 and runs == 0,
                "autonomous": runs > 0,
            }[row["arm"]]:
                reasons.append("wrong_tool_arm")
            for key in ("sourceChanged", "testAdded", "testsRetained"):
                if not run[key]:
                    reasons.append(key + "_missing")
            if check.get("status") != "verified":
                reasons.append(check.get("status", "unchecked"))
            if not scores:
                reasons.append("unrated")
            elif min(scores.values()) < 4:
                reasons.append("design_review")
    return {
        **{k: row[k] for k in ("id", "arm", "app", "repeat")},
        "attempted": trial.exists(),
        "submitted": run.get("status") == "submitted",
        "verified": check.get("status") == "verified",
        "scores": scores,
        "accepted": not reasons,
        "reasons": reasons,
        **{
            k: run.get(k)
            for k in (
                "ms",
                "tokens",
                "input",
                "output",
                "toolCalls",
                "mcpCalls",
                "featureRuns",
                "humanCorrections",
            )
        },
        "failedChecks": [
            k for k, value in check.get("checks", {}).items() if not value
        ],
    }


def describe(rows, field, accepted):
    values = sorted(row[field] for row in rows if row[field] is not None)
    total = sum(values) if len(values) == len(rows) and values else None
    return {
        "known": len(values),
        "missing": len(rows) - len(values),
        "p50": median(values) if values else None,
        "p95": values[ceil(0.95 * len(values)) - 1] if values else None,
        "total": total,
        "perAccepted": round(total / accepted, 2)
        if accepted and total is not None
        else None,
    }


def summary(rows):
    attempted = [r for r in rows if r["attempted"]]
    accepted = sum(r["accepted"] for r in rows)
    reviews = [r["scores"] for r in rows if r["scores"]]
    return {
        "assigned": len(rows),
        "attempted": len(attempted),
        "submitted": sum(r["submitted"] for r in rows),
        "verified": sum(r["verified"] for r in rows),
        "rated": len(reviews),
        "accepted": accepted,
        "acceptedOfAssigned": round(accepted / len(rows), 4),
        "reasons": dict(Counter(reason for r in rows for reason in r["reasons"])),
        "meanRatings": {k: round(mean(s[k] for s in reviews), 2) for k in RUBRIC}
        if reviews
        else {},
        **{
            k: describe(attempted, k, accepted)
            for k in (
                "ms",
                "tokens",
                "input",
                "output",
                "toolCalls",
                "mcpCalls",
                "featureRuns",
                "humanCorrections",
            )
        },
        "byApp": {
            app: sum(r["app"] == app and r["accepted"] for r in rows) for app in APPS
        },
    }


def score(out, study, path):
    ratings = ratings_for(path, study)
    rows = [assess(out, study, r, ratings) for r in study["assignments"]]
    return {
        "adapter": load_result(out / "adapter.json"),
        "verifier": load_result(out / "verifier.json"),
        "budget": study["budget"],
        "arms": {arm: summary([r for r in rows if r["arm"] == arm]) for arm in ARMS},
        "trials": rows,
    }
