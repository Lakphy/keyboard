"""Join the teacher cache by prefix only on training partitions. Never add a target to a retrieval pool."""
import sys
teacher = {line.split('\t')[0]: i for i, line in enumerate(open(sys.argv[1]))}
seen = set()
used = set()
for line in sys.stdin:
    domain, left, target = line.rstrip('\n').split('\t')
    if not 2 <= len(target) <= 4 or (left, target) in seen:
        continue
    seen.add((left, target))
    t = teacher.get(left, -1) if int(domain) < 2 and left not in used else -1
    if t >= 0:
        used.add(left)
    print(domain, left, target, t, sep='\t')
    if len(seen) >= 124000:
        break
print('positions', len(seen), 'teachers', len(used), file=sys.stderr)
