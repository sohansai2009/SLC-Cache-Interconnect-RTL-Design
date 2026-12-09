# ===== OpenSTA: SLC bank =====
# Run from the synth/ folder:  sta -no_splash -exit scripts/sta_slc_bank.tcl | tee reports/slc_bank_sta.rpt
read_liberty lib/NangateOpenCellLibrary_typical.lib
read_verilog reports/slc_bank_netlist.v
link_design slc_bank
read_sdc scripts/slc_bank.sdc

# ===== Activity from simulation (1 ns clock, full bank test) =====
read_vcd -scope tb/dut scripts/slc_bank.vcd
report_activity_annotation

puts "\n===== Worst setup path (any) ====="
report_checks -path_delay max -fields {input_pins fanout cap slew} -digits 3
puts "\n===== Worst setup path, register to register ====="
report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -data_pins] -fields {fanout cap slew} -digits 3
puts "\n===== Worst hold path ====="
report_checks -path_delay min -digits 3
puts "\n===== Summary ====="
report_wns
report_tns
report_worst_slack -max
report_worst_slack -min

puts "\n===== Power summary (VCD activity) ====="
report_power
