# ===== OpenSTA: snoop arbiter =====
# Run from the synth/ folder:  sta -no_splash -exit scripts/sta_arb.tcl | tee reports/snoop_arb_sta.rpt
read_liberty lib/NangateOpenCellLibrary_typical.lib
read_verilog reports/slc_x_bar_netlist.v
link_design SLC_X_Bar
read_sdc scripts/slc_x_bar.sdc

read_vcd -scope tb/dut scripts/xbar.vcd
report_activity_annotation
puts "\n===== Worst setup path (any) ====="
report_checks -path_delay max -fields {fanout cap slew} -digits 3
puts "\n===== Worst setup path, register to register ====="
report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -data_pins] -fields {fanout cap slew} -digits 3
puts "\n===== Worst hold path ====="
report_checks -path_delay min -digits 3
puts "\n===== Summary ====="
report_wns
report_tns
report_worst_slack -max
report_worst_slack -min
# ===== Power =====
# Switching activity: each input toggles 0.1 times per clock cycle, high 50% of the time

puts "\n===== Power summary ====="
report_power

puts "\n===== Top 10 power-consuming cells ====="
report_power -highest_power_instances 10
