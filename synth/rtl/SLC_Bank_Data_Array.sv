module slc_data_array #(
  parameter int NUM_SETS   = 64,
  parameter int NUM_WAYS   = 4,
  parameter int LINE_BYTES = 64,
  parameter int DATA_W     = LINE_BYTES*8          // 512
) (
  input  logic                         clk,

  // Write port (synchronous, byte-masked)
  input  logic                         wr_en,
  input  logic [$clog2(NUM_SETS)-1:0]  wr_set,
  input  logic [$clog2(NUM_WAYS)-1:0]  wr_way,
  input  logic [DATA_W-1:0]            wr_data,
  input  logic [LINE_BYTES-1:0]        wr_strb,    // byte i written when wr_strb[i]=1

  // Read port (combinational)
  input  logic [$clog2(NUM_SETS)-1:0]  rd_set,
  input  logic [$clog2(NUM_WAYS)-1:0]  rd_way,
  output logic [DATA_W-1:0]            rd_data
);

logic [DATA_W-1:0]  data [NUM_SETS-1:0][NUM_WAYS-1:0];

//write logic
always_ff @(posedge clk) begin
    if(wr_en) begin
        for(int i=0;i<LINE_BYTES;i++) begin
            if(wr_strb[i]) data[wr_set][wr_way][i*8+:8]<=wr_data[i*8+:8];
        end
    end
end

assign rd_data = data[rd_set][rd_way];

endmodule
