# ===== OpenSTA: slc_interconnect top-level =====
# Run from the synth/ folder:  sta -no_splash -exit scripts/sta_top.tcl | tee reports/slc_interconnect_sta.rpt
read_liberty lib/NangateOpenCellLibrary_typical.lib
read_verilog reports/slc_interconnect_with_skid_buffers_netlist.v
link_design slc_interconnect_with_skid_buffers
read_sdc scripts/slc_interconnect.sdc
set_max_transition 0.15 [current_design]

puts "\n===== Worst 10 setup paths (distinct endpoints) ====="
report_checks -path_delay max -group_path_count 10 -endpoint_path_count 1 -fields {fanout cap slew} -digits 3
report_checks -path_delay max -group_path_count 50 -endpoint_path_count 1 -format end
#puts "\n===== Worst 5 setup paths, register to register ====="
#report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -data_pins] -group_path_count 5 -endpoint_path_count 1 -digits 3

puts "\n===== Worst hold path ====="
report_checks -path_delay min -digits 3

puts "\n===== Summary ====="
report_wns
report_tns
report_worst_slack -max
report_worst_slack -min

puts "\n===== Power summary (vectorless) ====="
report_power
