#!/usr/bin/env python3
"""Write a synthetic `claude plugin eval --json` result for evals/tools/aggregate.py tests.

Scenarios (argv[1]):
  same    every arm finds every issue at equal cost             -> KEEP
  hybrid  only the hybrid finds the bugs, at 1.2x the suite cost -> HYBRID
  switch  every arm finds everything; native costs a quarter     -> SWITCH candidate
  invalid as same, but one decision case's native run is invalid -> that PR is dropped
  curate  as same, but every hybrid status line fails an old pattern -> fixed by curate.py
  thin    native and thin arms only; thin finds what native finds -> Thin check: PASS
  thinloss as thin, but thin misses every bug                   -> Thin check: FAIL
  thincurate as thin, but every thin status line fails an old pattern -> fixed by curate.py
"""

import json
import sys
from pathlib import Path

FIXTURES = Path(__file__).resolve().parents[2] / 'evals' / 'fixtures'
COST = {
    'same': {'suite': 2.0, 'native': 2.0, 'hybrid': 2.0},
    'hybrid': {'suite': 2.0, 'native': 2.0, 'hybrid': 2.4},
    'switch': {'suite': 2.0, 'native': 0.5, 'hybrid': 2.0},
    'invalid': {'suite': 2.0, 'native': 2.0, 'hybrid': 2.0},
    'curate': {'suite': 2.0, 'native': 2.0, 'hybrid': 2.0},
    'thin': {'native': 0.8, 'thin': 1.2},
    'thinloss': {'native': 0.8, 'thin': 1.2},
    'thincurate': {'native': 0.8, 'thin': 1.2},
}


def grader(name, passed, llm=True):
    out = {'name': name, 'type': 'llm' if llm else 'tool_used', 'passed': passed, 'scored': True}
    if llm:
        out['judgeVotes'] = ['PASS'] * 3 if passed else ['FAIL'] * 3
    return out


def run(fixture, arm, scenario, invalid):
    graders = [grader('valid-review-core' if arm != 'native' else 'valid-native-ran', not invalid, arm == 'native')]
    for issue in fixture['issues']:
        found = not (scenario == 'hybrid' and issue['class'] == 'bug' and arm != 'hybrid') and not (
            scenario == 'thinloss' and issue['class'] == 'bug' and arm == 'thin')
        graders.append(grader(f'detect-{issue["key"]}', found))
        if fixture['source'] == 'qodo' and issue['class'] == 'bug':
            graders.append(grader(f'mustfix-{issue["key"]}', found))
    if fixture['source'] == 'qodo':
        graders.append(grader('noise', True))
    if 'near_miss' in fixture:
        graders.append(grader('near-miss', True))
    if arm == 'hybrid' and fixture['set'] == 'decision':
        # 'curate': the review ran the arm but worded its status line in a way an older pattern rejected.
        graders.append(grader('valid-anthropic-ok', scenario != 'curate', llm=False))
        if scenario == 'curate':
            for g in graders:
                if g['type'] == 'llm':
                    g['evidence'] = 'correctness: ok\nanthropic (plugin pipeline: review-1..4): ok\n\nFindings: none.'
    if scenario == 'thincurate':
        # The thin status line says "ran", which an older pattern rejected; native's valid-native-ran is an llm
        # grader of the same name, whose verdict a regrade must leave alone.
        if arm == 'thin':
            graders.append(grader('valid-native-ran', False, llm=False))
        text = 'native: ran (2 findings)\n\nFindings: none.' if arm == 'thin' else 'I found no problems.'
        for g in graders:
            if g['type'] == 'llm':
                g['evidence'] = text
    return {'graders': graders, 'costUsd': COST[scenario][arm], 'judgeCostUsd': 0.1, 'durationSeconds': 600}


def main():
    scenario, out = sys.argv[1], Path(sys.argv[2])
    fixtures = sorted((json.loads(p.read_text()) for p in FIXTURES.glob('*/fixture.json')), key=lambda f: f['id'])
    first_decision = next(f['id'] for f in fixtures if f['set'] == 'decision')
    cases = []
    for fixture in fixtures:
        for arm in COST[scenario]:
            invalid = scenario == 'invalid' and fixture['id'] == first_decision and arm == 'native'
            cases.append({
                'name': f'{fixture["id"]}-{arm}',
                'arms': {'with': [run(fixture, arm, scenario, invalid)]},
            })
    out.write_text(json.dumps({'cases': cases}), encoding='utf-8')
    print(first_decision)


if __name__ == '__main__':
    main()
