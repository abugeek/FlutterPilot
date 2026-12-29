"""Local stand-in for codex exec. Only used by self_test.py."""
import json
from pathlib import Path
import sys

assert not Path('test').exists()
assert not Path('.codex/hooks.json').exists()
if 'resume' in sys.argv:
    assert sys.argv[-2] == 'fake-thread' and 'FAIL' in sys.argv[-1]
fp = Path('.agents/skills/flutterpilot/SKILL.md').exists()
assert fp == any('mcp_servers.flutterpilot.command=' in arg for arg in sys.argv)
assert fp == ('fp_sdk:' in Path('pubspec.yaml').read_text())
print(json.dumps(dict(type='thread.started', thread_id='fake-thread')))
print(json.dumps(dict(type='turn.started')))
print(json.dumps(dict(type='item.completed', item=dict(type='command_execution'))))
print(json.dumps(dict(type='item.completed', item=dict(type='agent_message', text='Done.\nSTATUS VERIFIED\nBUG NO'))))
print(json.dumps(dict(type='turn.completed', usage=dict(input_tokens=50, cached_input_tokens=4, output_tokens=5))))
