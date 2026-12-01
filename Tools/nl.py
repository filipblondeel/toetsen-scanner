# Applies Dutch translations of exact string literals to a Swift file.
import sys, json
path, table = sys.argv[1], json.load(open(sys.argv[2]))
s = open(path).read()
missing = []
for en, nl in table.items():
    q = '"' + en + '"'
    if q not in s: missing.append(en); continue
    s = s.replace(q, '"' + nl + '"')
open(path, "w").write(s)
print(f"{path}: {len(table) - len(missing)} replaced" + (f", not found: {missing}" if missing else ""))
