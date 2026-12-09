#!/usr/bin/env python3
"""
upsize_inst.py  -  upsize flops in a Yosys netlist, selected by instance-name prefix.

usage:
  python3 upsize_inst.py <in.v> <out.v> "<instance prefix>" [from_cell] [to_cell]

  <instance prefix>  start of the instance name as STA prints it (no leading backslash),
                     e.g.  gen_slice_bank[3].u_slice.set_vector_one_hot[
                     (ending with "[" selects every bit of that register)
  from_cell / to_cell  default DFF_X1 -> DFF_X2

Only the cell type changes (same pins, same function), so the logic is unchanged.
"""
import re, sys

if len(sys.argv) < 4:
    print(__doc__); sys.exit(1)
src, dst, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
frm = sys.argv[4] if len(sys.argv) > 4 else "DFF_X1"
to  = sys.argv[5] if len(sys.argv) > 5 else "DFF_X2"

text = open(src).read()
pat = re.compile(r'(^\s*)' + re.escape(frm) + r'(\s+\\' + re.escape(prefix) + r')', re.M)
text, n = pat.subn(r'\g<1>' + to + r'\g<2>', text)
open(dst, "w").write(text)
print(f"{prefix}*  : upsized {n} x {frm} -> {to}")
