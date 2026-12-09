import sys
path, sig = sys.argv[1], sys.argv[2]
text = open(path).read()
blocks = text.split(");")            # each cell instance ends with ");"
count = 0
for k, b in enumerate(blocks):
    if b.lstrip().startswith("DFF_X1") and (".Q(\\" + sig + "[") in b:
        blocks[k] = b.replace("DFF_X1", "DFF_X2", 1)
        count += 1
open(path, "w").write(");".join(blocks))
print(f"upsized {count} flops driving {sig}")
