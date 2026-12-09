# ===== Timing constraints: slc_interconnect top-level =====
# Clock: 1 GHz (library time unit is ns)
create_clock -name clk -period 1.0 [get_ports clk]
# Margin for clock jitter/skew (ideal clock before layout)
set_clock_uncertainty 0.05 [get_clocks clk]
# Inputs arrive 0.2 ns after the clock edge
set_input_delay  0.2 -clock clk [delete_from_list [all_inputs] [get_ports clk]]
# Outputs must be ready 0.2 ns before the next edge
set_output_delay 0.2 -clock clk [all_outputs]
# Realistic drive strength on data/control inputs (not clk, not reset)
set_driving_cell -lib_cell BUF_X2 [delete_from_list [all_inputs] [get_ports {clk rst_n}]]
# Reset: assume it is distributed by a buffer tree (as any real flow does),
# so each flop sees a sharp edge instead of one BUF_X2 driving ~2600 pins
set_input_transition 0.1 [get_ports rst_n]
set_load 2.0 [all_outputs]
set_false_path -from [get_ports rst_n]
