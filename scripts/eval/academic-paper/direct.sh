#!/bin/bash
# direct.sh NAME MODEL EFFORT : plain codex exec on a fresh copy of the seed
S=$(cd "$(dirname "$0")" && pwd); D=$S/runs/$1; rm -rf $D; mkdir -p $S/runs; cp -R $S/seed $D; cd $D
git init -q -b main; git add -A; git -c user.name=qa -c user.email=qa@example.invalid commit -qm seed
date +%s > $S/runs/$1.start
codex exec --json -m "$2" -c model_reasoning_effort="\"$3\"" -C "$D" -s workspace-write - < $S/goal.txt > $S/runs/$1.jsonl 2> $S/runs/$1.err; echo "exit $?"
date +%s > $S/runs/$1.end; grep '"turn.completed"' $S/runs/$1.jsonl | tail -1; python3 $S/score.py $S/seed $D > $S/runs/$1.score.json; python3 -c "import json;d=json.load(open('$S/runs/$1.score.json'));print(d['score'],d['total'],[ (i['item'],i['evidence']) for i in d['items'] if not i['ok']])"
