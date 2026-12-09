// Sits between the N_PERIPH req_skid_buffer instances and the crossbar.
// Bundles the individual x_req_* outputs from each skid buffer into the
// packed arrays the crossbar p_req_* ports expect, and routes p_req_ready[i]
// back to the matching skid buffer.  Pure combinational — no logic.

module req_channel_aggregator #(
  parameter int N_PERIPH   = 4,
  parameter int ADDR_W     = 32,
  parameter int LINE_BYTES = 64,
  parameter int DATA_W     = LINE_BYTES * 8
)(
  // From req skid buffers (index i = peripheral i)
  input  logic [N_PERIPH-1:0]                  skid_x_req_valid,
  output logic [N_PERIPH-1:0]                  skid_x_req_ready,
  input  logic [N_PERIPH-1:0]                  skid_x_req_write,
  input  logic [N_PERIPH-1:0][ADDR_W-1:0]      skid_x_req_addr,
  input  logic [N_PERIPH-1:0][DATA_W-1:0]      skid_x_req_wdata,
  input  logic [N_PERIPH-1:0][LINE_BYTES-1:0]  skid_x_req_wstrb,

  // To crossbar p_req_* ports
  output logic [N_PERIPH-1:0]                  p_req_valid,
  input  logic [N_PERIPH-1:0]                  p_req_ready,
  output logic [N_PERIPH-1:0]                  p_req_write,
  output logic [N_PERIPH-1:0][ADDR_W-1:0]      p_req_addr,
  output logic [N_PERIPH-1:0][DATA_W-1:0]      p_req_wdata,
  output logic [N_PERIPH-1:0][LINE_BYTES-1:0]  p_req_wstrb
);

  assign p_req_valid      = skid_x_req_valid;
  assign p_req_write      = skid_x_req_write;
  assign p_req_addr       = skid_x_req_addr;
  assign p_req_wdata      = skid_x_req_wdata;
  assign p_req_wstrb      = skid_x_req_wstrb;
  assign skid_x_req_ready = p_req_ready;

endmodule
