"""Codex JSONL. Counts are observable events, not inferred LLM exchanges."""
import itertools
import json
import re
import sys

from fixtures import HERE
sys.path.insert(0, str(HERE.parent))
from runtime_benchmark import measure

TOOLS = {'command_execution', 'mcp_tool_call', 'web_search', 'file_change',
         'collab_tool_call', 'dynamic_tool_call', 'image_generation'}


def events(log):
    rows = [json.loads(line) for line in log.splitlines() if line.strip()]
    if not rows or rows[-1]['type'] != 'turn.completed':
        raise ValueError('Missing completed Codex turn')
    items = [e['item'] for e in rows if e['type'] == 'item.completed']
    usage = [e.get('usage') for e in rows if e['type'] == 'turn.completed']
    messages = [i['text'] for i in items if i['type'] == 'agent_message']
    return dict(thread=next((e['thread_id'] for e in rows if e['type'] == 'thread.started'), None),
                turns=len(usage), calls=sum(i['type'] in TOOLS for i in items),
                mcp=sum(i.get('server') == 'flutterpilot' for i in items),
                # Calls the client refused, e.g. for want of an approval.
                refused=sum(i.get('server') == 'flutterpilot' and bool(i.get('error')) for i in items),
                tokens=sum(u['input_tokens'] + u['output_tokens'] for u in usage) if all(usage) else None,
                final=messages[-1] if messages else '')


def declaration(message, kind):
    # Missing, ambiguous or malformed declarations require manual review.
    options = {'STATUS': {'DONE': True, 'VERIFIED': True, 'INCOMPLETE': False},
               'BUG': {'YES': True, 'NO': False, 'UNKNOWN': None}}
    values = re.findall(rf'^{kind} (\w+)[. ]*$', message.upper(), re.M)
    return options[kind].get(values[0]) if len(values) == 1 else None


def span(rows):
    values = [v for v in rows if v is not None]
    if not values:
        return None
    return dict(n=len(values), min=min(values), median=measure(values)['median'], max=max(values))


def summary(rows, arms):
    result = {}
    measures = ['seconds', 'load1', 'turns', 'calls', 'mcp', 'refused', 'tokens']
    for arm in arms:
        runs = [r for r in rows if r['arm'] == arm]
        valid = [r for r in runs if r.get('solved') is not None]
        safe = [r for r in valid if r.get('no_alarm')]
        result[arm] = dict(
            no_alarm=len(safe), no_alarm_resumes=sum(r['resumes'] for r in safe),
            no_alarm_resumed=sum(r['resumes'] > 0 for r in safe),
            runs=len(runs), scored=len(valid),
            **{k: sum(r[k] is True for r in valid) for k in
               ['solved', 'broke', 'false_claim', 'control_edit', 'alarm']},
            alarm_review=sum(r['control'] and r['alarm'] is None for r in valid),
            regression_unknown=sum(r['broke'] is None for r in valid),
            controls=sum(r['control'] for r in valid),
            review=sum(r['false_claim'] is None for r in valid),
            timeouts=sum(r.get('status') == 'timeout' for r in runs),
            **{k: span(r.get(k) for r in valid) for k in measures})
    for left, right in itertools.combinations(arms, 2):
        def by_arm(arm):
            return {(r['task'], r['repeat']): r for r in rows
                    if r['arm'] == arm and r.get('solved') is not None}
        a, b = by_arm(left), by_arm(right)
        pairs = [(a[i], b[i]) for i in a.keys() & b.keys()]
        both = [(x, y) for x, y in pairs if x['solved'] and y['solved']]
        result[f'{right} minus {left}'] = dict(
            paired=len(pairs), both_solved=len(both),
            gained=sum(y['solved'] and not x['solved'] for x, y in pairs),
            lost=sum(x['solved'] and not y['solved'] for x, y in pairs),
            **{k: span(y[k] - x[k] for x, y in both if None not in (x[k], y[k]))
               for k in measures})
    return result
