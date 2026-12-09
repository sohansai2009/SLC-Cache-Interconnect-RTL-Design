# ===== Timing constraints: snoop arbiter =====
# Clock: 1 GHz (library time unit is ns)
create_clock -name clk -period 1.0 [get_ports clk]
# Margin for clock jitter/skew (ideal clock before layout)
set_clock_uncertainty 0.05 [get_clocks clk]
# Inputs arrive 0.2 ns after the clock edge (logic in the block that drives us)
set_input_delay  0.2 -clock clk [delete_from_list [all_inputs] [get_ports clk]]
# Outputs must be ready 0.2 ns before the next edge (logic in the block we drive)
set_output_delay 0.2 -clock clk [all_outputs]
# Realistic drive strength on inputs and load on outputs
set_driving_cell -lib_cell BUF_X2 [delete_from_list [all_inputs] [get_ports clk]]
set_load 2.0 [all_outputs]
set_false_path -from [get_ports rst_n]
