#!/usr/bin/env python3
"""
buffer_net.py  -  insert a one-level buffer tree on a high-fanout net in a Yosys netlist.

usage:
  python3 buffer_net.py <in.v> <out.v> "<driver instance>" <pin> <loads_per_buf> [buf_cell]

  <driver instance>  instance name exactly as STA prints it, without the leading backslash
                     e.g.  gen_slice_bank[0].u_slice.b_rsp_id_reg[0]_DFF_X1_Q
  <pin>              driver output pin whose net gets buffered: Q or QN
  <loads_per_buf>    how many load pins each buffer drives (e.g. 64)
  [buf_cell]         Nangate buffer cell, default BUF_X8 (pins A -> Z)

What it does:
  1. finds the net on <driver>/<pin>
  2. finds every load pin connected to that net (all other instances)
  3. creates ceil(N / loads_per_buf) buffers, all driven by the original net
  4. moves each group of loads onto its own buffer output
The logic is unchanged; only the electrical structure of that one net changes.
"""
import re, sys, math

def main():
    if len(sys.argv) < 6:
        print(__doc__); sys.exit(1)
    src, dst, drv, pin, per = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
    cell = sys.argv[6] if len(sys.argv) > 6 else "BUF_X8"
    text = open(src).read()

    # ---- 1. locate the driver instance and the net on its output pin
    m = re.search(r'\\' + re.escape(drv) + r'\s+\(', text)
    if not m:
        sys.exit(f"driver instance not found: {drv}")
    end = text.index(");", m.end())
    block = text[m.start():end]
    pm = re.search(r'\.' + pin + r'\(\s*(.*?)\s*\)\s*(,|$)', block, re.S)
    if not pm:
        sys.exit(f"pin .{pin}( not found on {drv}")
    net = pm.group(1).strip()
    print(f"net on {drv}/{pin}: {net}")

    # ---- 2. every pin connection to that net, outside the driver block
    pat = re.compile(r'(\.\w+\(\s*)' + re.escape(net) + r'(\s*\))')
    hits = [h for h in pat.finditer(text) if not (m.start() <= h.start() < end)]
    n = len(hits)
    assigns = len(re.findall(r'assign[^;]*' + re.escape(net) + r'[^;]*;', text))
    if n == 0:
        sys.exit("no loads found on that net")
    nbuf = math.ceil(n / per)
    print(f"loads found: {n}  ->  {nbuf} x {cell} ({per} loads each)")
    if assigns:
        print(f"note: {assigns} assign statement(s) also use this net; they stay on the original net")

    # ---- 3/4. rewrite loads group by group (back to front so offsets stay valid)
    tag = re.sub(r'\W', '_', drv) + "_" + pin
    out = text
    for idx in range(n - 1, -1, -1):
        h = hits[idx]
        bnet = f"fobuf_{tag}_{idx // per}"
        out = out[:h.start()] + h.group(1) + bnet + h.group(2) + out[h.end():]

    # escaped identifiers must be terminated by a space, so keep one after the net name
    decl = [f"  wire fobuf_{tag}_{g};" for g in range(nbuf)]
    inst = [f"  {cell} fobuf_{tag}_inst_{g} (\n    .A({net} ),\n    .Z(fobuf_{tag}_{g})\n  );" for g in range(nbuf)]
    # wire declarations go right after the module header (before any use); buffers go before endmodule
    k = out.rfind("endmodule")
    out = out[:k] + "\n".join(inst) + "\n" + out[k:]
    hdr = re.search(r'\bmodule\b[^;]*;', out)
    out = out[:hdr.end()] + "\n" + "\n".join(decl) + out[hdr.end():]
    open(dst, "w").write(out)
    print(f"wrote {dst}")

if __name__ == "__main__":
    main()
