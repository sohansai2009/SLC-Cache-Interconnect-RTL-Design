// Top-level SLC interconnect with skid buffers on every peripheral req channel.
//
// Signal flow:
//   Req:  peripheral → req_skid_buffer[i] → req_channel_aggregator → SLC_X_Bar
//   Rsp:  SLC_X_Bar → peripheral  (direct; no rsp skid buffers)
//
// Rsp skid buffers are omitted: the crossbar is guaranteed to respond in order,
// so each peripheral samples its response in the same cycle the crossbar issues it.
//
// Everything downstream of the crossbar (slices, banks, snoop arbiter)
// is identical to slc_interconnect.

module slc_interconnect_with_skid_buffers #(
  parameter int ADDR_W     = 32,
  parameter int LINE_BYTES = 64,
  parameter int DATA_W     = LINE_BYTES*8,
  parameter int N_BANKS    = 4,
  parameter int N_PERIPH   = 4
)(
  // ======================= Global =======================
  input  logic                      clk,
  input  logic                      rst_n,

  // ======================= Audio (crossbar port 1) =======================
  input  logic                      audio_req_valid,
  output logic                      audio_req_ready,
  input  logic                      audio_req_write,
  input  logic [ADDR_W-1:0]         audio_req_addr,
  input  logic [DATA_W-1:0]         audio_req_wdata,
  input  logic [LINE_BYTES-1:0]     audio_req_wstrb,
  output logic                      audio_rsp_valid,
  input  logic                      audio_rsp_ready,
  output logic                      audio_rsp_write,
  output logic [DATA_W-1:0]         audio_rsp_rdata,

  // ======================= Camera (crossbar port 0) =======================
  input  logic                      camera_req_valid,
  output logic                      camera_req_ready,
  input  logic                      camera_req_write,
  input  logic [ADDR_W-1:0]         camera_req_addr,
  input  logic [DATA_W-1:0]         camera_req_wdata,
  input  logic [LINE_BYTES-1:0]     camera_req_wstrb,
  output logic                      camera_rsp_valid,
  input  logic                      camera_rsp_ready,
  output logic                      camera_rsp_write,
  output logic [DATA_W-1:0]         camera_rsp_rdata,

  // ======================= L3 (crossbar port 2 + snoop arbiter) =======================
  input  logic                      l3_req_valid,
  output logic                      l3_req_ready,
  input  logic                      l3_req_write,
  input  logic [ADDR_W-1:0]         l3_req_addr,
  input  logic [DATA_W-1:0]         l3_req_wdata,
  input  logic [LINE_BYTES-1:0]     l3_req_wstrb,
  output logic                      l3_rsp_valid,
  input  logic                      l3_rsp_ready,
  output logic                      l3_rsp_write,
  output logic [DATA_W-1:0]         l3_rsp_rdata,
  // Snoop req (arbiter → L3)
  output logic                      l3_snp_req_valid,
  input  logic                      l3_snp_req_ready,
  output logic [ADDR_W-1:0]         l3_snp_req_addr,
  output logic                      l3_snp_req_write,
  output logic [LINE_BYTES-1:0]     l3_snp_req_wstrb,
  // Snoop rsp (L3 → arbiter)
  input  logic                      l3_snp_rsp_valid,
  output logic                      l3_snp_rsp_ready,
  input  logic                      l3_snp_rsp_wb,
  input  logic                      l3_snp_rsp_evict,
  input  logic [DATA_W-1:0]         l3_snp_rsp_data,
  // Clean eviction notice (L3 → crossbar → slice)
  input  logic                      l3_clean_eviction_notice_req,
  // Crossbar-acceptance feedback and write-back kill (L3 coherence)
  output logic                      l3_req_xbar_accepted,
  input  logic                      l3_main_kill,
  input  logic                      l3_skid_kill,

  // ======================= GPU (crossbar port 3) =======================
  input  logic                      gpu_req_valid,
  output logic                      gpu_req_ready,
  input  logic                      gpu_req_write,
  input  logic [ADDR_W-1:0]         gpu_req_addr,
  input  logic [DATA_W-1:0]         gpu_req_wdata,
  input  logic [LINE_BYTES-1:0]     gpu_req_wstrb,
  output logic                      gpu_rsp_valid,
  input  logic                      gpu_rsp_ready,
  output logic                      gpu_rsp_write,
  output logic [DATA_W-1:0]         gpu_rsp_rdata,

  // ======================= DRAM channels =======================
  output logic [N_BANKS-1:0]                 dram_req_valid,
  input  logic [N_BANKS-1:0]                 dram_req_ready,
  output logic [N_BANKS-1:0]                 dram_req_write,
  output logic [N_BANKS-1:0][ADDR_W-1:0]     dram_req_addr,
  output logic [N_BANKS-1:0][DATA_W-1:0]     dram_req_wdata,
  input  logic [N_BANKS-1:0]                 dram_rsp_valid,
  output logic [N_BANKS-1:0]                 dram_rsp_ready,
  input  logic [N_BANKS-1:0][DATA_W-1:0]     dram_rsp_rdata
);

  // =========================================================================
  //  Local parameters
  // =========================================================================
  localparam int ID_W     = 4;
  localparam int L3_PORT  = 2;
  localparam int GPU_PORT = 3;

  // =========================================================================
  //  Internal wires — peripheral req side (packed arrays, 0=camera 1=audio 2=l3 3=gpu)
  // =========================================================================
  logic [N_PERIPH-1:0]                  periph_req_valid;
  logic [N_PERIPH-1:0]                  periph_req_write;
  logic [N_PERIPH-1:0][ADDR_W-1:0]      periph_req_addr;
  logic [N_PERIPH-1:0][DATA_W-1:0]      periph_req_wdata;
  logic [N_PERIPH-1:0][LINE_BYTES-1:0]  periph_req_wstrb;
  logic [N_PERIPH-1:0]                  periph_req_ready;  // skid buffer → peripheral

  // =========================================================================
  //  Internal wires — req skid buffers → aggregator
  // =========================================================================
  logic [N_PERIPH-1:0]                  skb_x_req_valid;
  logic [N_PERIPH-1:0]                  skb_x_req_ready;
  logic [N_PERIPH-1:0]                  skb_x_req_write;
  logic [N_PERIPH-1:0]                  skb_x_clean_eviction_notice;
  logic [N_PERIPH-1:0][ADDR_W-1:0]      skb_x_req_addr;
  logic [N_PERIPH-1:0][DATA_W-1:0]      skb_x_req_wdata;
  logic [N_PERIPH-1:0][LINE_BYTES-1:0]  skb_x_req_wstrb;

  // =========================================================================
  //  Internal wires — aggregator → crossbar  (p_req_*)
  // =========================================================================
  logic [N_PERIPH-1:0]                  p_req_valid;
  logic [N_PERIPH-1:0]                  p_req_ready;
  logic [N_PERIPH-1:0]                  p_req_write;
  logic [N_PERIPH-1:0][ADDR_W-1:0]      p_req_addr;
  logic [N_PERIPH-1:0][DATA_W-1:0]      p_req_wdata;
  logic [N_PERIPH-1:0][LINE_BYTES-1:0]  p_req_wstrb;

  // =========================================================================
  //  Internal wires — crossbar rsp → peripherals  (p_rsp_*)
  // =========================================================================
  logic [N_PERIPH-1:0]                  p_rsp_valid;
  logic [N_PERIPH-1:0]                  p_rsp_ready;
  logic [N_PERIPH-1:0]                  p_rsp_write;
  logic [N_PERIPH-1:0][DATA_W-1:0]      p_rsp_rdata;

  // =========================================================================
  //  Internal wires — crossbar ↔ slice  (b_*)
  // =========================================================================
  logic [N_BANKS-1:0]                   b_req_valid;
  logic [N_BANKS-1:0]                   b_req_ready;
  logic [N_BANKS-1:0]                   b_req_write;
  logic [N_BANKS-1:0][ADDR_W-1:0]       b_req_addr;
  logic [N_BANKS-1:0][DATA_W-1:0]       b_req_wdata;
  logic [N_BANKS-1:0][LINE_BYTES-1:0]   b_req_wstrb;
  logic [N_BANKS-1:0][ID_W-1:0]         b_req_id;
  logic [N_BANKS-1:0]                   b_l3_clean_eviction_notice_req;

  logic [N_BANKS-1:0]                   b_rsp_valid;
  logic [N_BANKS-1:0]                   b_rsp_ready;
  logic [N_BANKS-1:0]                   b_rsp_write;
  logic [N_BANKS-1:0][DATA_W-1:0]       b_rsp_rdata;
  logic [N_BANKS-1:0][ID_W-1:0]         b_rsp_id;

  // =========================================================================
  //  Internal wires — slice ↔ bank  (sl_*)
  // =========================================================================
  logic [N_BANKS-1:0]                   sl_req_valid;
  logic [N_BANKS-1:0]                   sl_req_ready;
  logic [N_BANKS-1:0]                   sl_req_write;
  logic [N_BANKS-1:0][ADDR_W-1:0]       sl_req_addr;
  logic [N_BANKS-1:0][DATA_W-1:0]       sl_req_wdata;
  logic [N_BANKS-1:0][LINE_BYTES-1:0]   sl_req_wstrb;
  logic [N_BANKS-1:0][ID_W-1:0]         sl_req_id;

  logic [N_BANKS-1:0]                   sl_rsp_valid;
  logic [N_BANKS-1:0]                   sl_rsp_ready;
  logic [N_BANKS-1:0]                   sl_rsp_write;
  logic [N_BANKS-1:0][DATA_W-1:0]       sl_rsp_rdata;
  logic [N_BANKS-1:0][ID_W-1:0]         sl_rsp_id;

  // =========================================================================
  //  Internal wires — slice ↔ snoop arbiter
  // =========================================================================
  logic [N_BANKS-1:0]                   s_snp_req_valid;
  logic [N_BANKS-1:0]                   s_snp_req_ready;
  logic [N_BANKS-1:0][ADDR_W-1:0]       s_snp_req_addr;
  logic [N_BANKS-1:0]                   s_snp_req_write;
  logic [N_BANKS-1:0][LINE_BYTES-1:0]   s_snp_req_wstrb;

  logic [N_BANKS-1:0]                   s_snp_rsp_valid;
  logic [N_BANKS-1:0]                   s_snp_rsp_ready;
  logic                                 s_snp_rsp_wb;
  logic                                 s_snp_rsp_evict;
  logic [DATA_W-1:0]                    s_snp_rsp_data;

  // crossbar accepts L3's req from skid buffer main slot
  assign l3_req_xbar_accepted = p_req_valid[L3_PORT] && p_req_ready[L3_PORT];

  // =========================================================================
  //  Peripheral req port assignment  (0=camera 1=audio 2=l3 3=gpu)
  // =========================================================================
  assign periph_req_valid[0]  = camera_req_valid;
  assign periph_req_valid[1]  = audio_req_valid;
  assign periph_req_valid[2]  = l3_req_valid;
  assign periph_req_valid[3]  = gpu_req_valid;

  assign periph_req_write[0]  = camera_req_write;
  assign periph_req_write[1]  = audio_req_write;
  assign periph_req_write[2]  = l3_req_write;
  assign periph_req_write[3]  = gpu_req_write;

  assign periph_req_addr[0]   = camera_req_addr;
  assign periph_req_addr[1]   = audio_req_addr;
  assign periph_req_addr[2]   = l3_req_addr;
  assign periph_req_addr[3]   = gpu_req_addr;

  assign periph_req_wdata[0]  = camera_req_wdata;
  assign periph_req_wdata[1]  = audio_req_wdata;
  assign periph_req_wdata[2]  = l3_req_wdata;
  assign periph_req_wdata[3]  = gpu_req_wdata;

  assign periph_req_wstrb[0]  = camera_req_wstrb;
  assign periph_req_wstrb[1]  = audio_req_wstrb;
  assign periph_req_wstrb[2]  = l3_req_wstrb;
  assign periph_req_wstrb[3]  = gpu_req_wstrb;

  assign camera_req_ready = periph_req_ready[0];
  assign audio_req_ready  = periph_req_ready[1];
  assign l3_req_ready     = periph_req_ready[2];
  assign gpu_req_ready    = periph_req_ready[3];

  // =========================================================================
  //  Crossbar rsp → peripheral ports (direct; no skid buffers)
  // =========================================================================
  assign camera_rsp_valid = p_rsp_valid[0];
  assign audio_rsp_valid  = p_rsp_valid[1];
  assign l3_rsp_valid     = p_rsp_valid[2];
  assign gpu_rsp_valid    = p_rsp_valid[3];

  assign camera_rsp_write = p_rsp_write[0];
  assign audio_rsp_write  = p_rsp_write[1];
  assign l3_rsp_write     = p_rsp_write[2];
  assign gpu_rsp_write    = p_rsp_write[3];

  assign camera_rsp_rdata = p_rsp_rdata[0];
  assign audio_rsp_rdata  = p_rsp_rdata[1];
  assign l3_rsp_rdata     = p_rsp_rdata[2];
  assign gpu_rsp_rdata    = p_rsp_rdata[3];

  assign p_rsp_ready[0]   = camera_rsp_ready;
  assign p_rsp_ready[1]   = audio_rsp_ready;
  assign p_rsp_ready[2]   = l3_rsp_ready;
  assign p_rsp_ready[3]   = gpu_rsp_ready;

  // =========================================================================
  //  Req skid buffer instances  (one per peripheral)
  // =========================================================================
  genvar i;
  generate
    for (i = 0; i < N_PERIPH; i++) begin : gen_req_skid
      req_skid_buffer #(
        .ADDR_W    (ADDR_W),
        .LINE_BYTES(LINE_BYTES),
        .DATA_W    (DATA_W)
      ) u_req_skid (
        .clk        (clk),
        .rst_n      (rst_n),
        .req_valid  (periph_req_valid[i]),
        .req_ready  (periph_req_ready[i]),
        .req_write  (periph_req_write[i]),
        .req_addr   (periph_req_addr[i]),
        .req_wdata  (periph_req_wdata[i]),
        .req_wstrb  (periph_req_wstrb[i]),
        .clean_eviction_notice  (i == L3_PORT ? l3_clean_eviction_notice_req : 1'b0),
        .x_req_valid            (skb_x_req_valid[i]),
        .x_req_ready            (skb_x_req_ready[i]),
        .x_req_write            (skb_x_req_write[i]),
        .x_req_addr             (skb_x_req_addr[i]),
        .x_req_wdata            (skb_x_req_wdata[i]),
        .x_req_wstrb            (skb_x_req_wstrb[i]),
        .x_clean_eviction_notice(skb_x_clean_eviction_notice[i]),
        .main_kill(i == L3_PORT ? l3_main_kill : 1'b0),
        .skid_kill(i == L3_PORT ? l3_skid_kill : 1'b0)
      );
    end
  endgenerate

  // =========================================================================
  //  Req channel aggregator
  // =========================================================================
  req_channel_aggregator #(
    .N_PERIPH   (N_PERIPH),
    .ADDR_W     (ADDR_W),
    .LINE_BYTES (LINE_BYTES),
    .DATA_W     (DATA_W)
  ) u_req_agg (
    .skid_x_req_valid(skb_x_req_valid),
    .skid_x_req_ready(skb_x_req_ready),
    .skid_x_req_write(skb_x_req_write),
    .skid_x_req_addr (skb_x_req_addr),
    .skid_x_req_wdata(skb_x_req_wdata),
    .skid_x_req_wstrb(skb_x_req_wstrb),
    .p_req_valid     (p_req_valid),
    .p_req_ready     (p_req_ready),
    .p_req_write     (p_req_write),
    .p_req_addr      (p_req_addr),
    .p_req_wdata     (p_req_wdata),
    .p_req_wstrb     (p_req_wstrb)
  );

  // =========================================================================
  //  Crossbar instance
  // =========================================================================
  SLC_X_Bar #(
    .N_PERIPH   (N_PERIPH),
    .N_BANKS    (N_BANKS),
    .ADDR_W     (ADDR_W),
    .LINE_BYTES (LINE_BYTES),
    .DATA_W     (DATA_W),
    .ID_W       (ID_W)
  ) u_xbar (
    .clk                            (clk),
    .rst_n                          (rst_n),
    .p_req_valid                    (p_req_valid),
    .p_req_ready                    (p_req_ready),
    .p_req_write                    (p_req_write),
    .p_req_addr                     (p_req_addr),
    .p_req_wdata                    (p_req_wdata),
    .p_req_wstrb                    (p_req_wstrb),
    .p_l3_clean_eviction_notice_req (skb_x_clean_eviction_notice[L3_PORT]),
    .p_rsp_valid                    (p_rsp_valid),
    .p_rsp_ready                    (p_rsp_ready),
    .p_rsp_write                    (p_rsp_write),
    .p_rsp_rdata                    (p_rsp_rdata),
    .b_req_valid                    (b_req_valid),
    .b_req_ready                    (b_req_ready),
    .b_req_write                    (b_req_write),
    .b_req_addr                     (b_req_addr),
    .b_req_wdata                    (b_req_wdata),
    .b_req_wstrb                    (b_req_wstrb),
    .b_req_id                       (b_req_id),
    .b_l3_clean_eviction_notice_req (b_l3_clean_eviction_notice_req),
    .b_rsp_valid                    (b_rsp_valid),
    .b_rsp_ready                    (b_rsp_ready),
    .b_rsp_write                    (b_rsp_write),
    .b_rsp_rdata                    (b_rsp_rdata),
    .b_rsp_id                       (b_rsp_id)
  );

  // =========================================================================
  //  Snoop arbiter instance
  // =========================================================================
  snoop_arb #(
    .N_SLICES   (4),
    .MAX_OUT    (2),
    .ADDR_W     (ADDR_W),
    .LINE_BYTES (LINE_BYTES),
    .DATA_W     (DATA_W)
  ) u_snp_arb (
    .clk              (clk),
    .rst_n            (rst_n),
    .s_snp_req_valid  (s_snp_req_valid),
    .s_snp_req_ready  (s_snp_req_ready),
    .s_snp_req_addr   (s_snp_req_addr),
    .s_snp_req_write  (s_snp_req_write),
    .s_snp_req_wstrb  (s_snp_req_wstrb),
    .l3_snp_req_valid (l3_snp_req_valid),
    .l3_snp_req_ready (l3_snp_req_ready),
    .l3_snp_req_addr  (l3_snp_req_addr),
    .l3_snp_req_write (l3_snp_req_write),
    .l3_snp_req_wstrb (l3_snp_req_wstrb),
    .s_snp_rsp_valid  (s_snp_rsp_valid),
    .s_snp_rsp_ready  (s_snp_rsp_ready),
    .s_snp_rsp_wb     (s_snp_rsp_wb),
    .s_snp_rsp_evict  (s_snp_rsp_evict),
    .s_snp_rsp_data   (s_snp_rsp_data),
    .l3_snp_rsp_valid (l3_snp_rsp_valid),
    .l3_snp_rsp_ready (l3_snp_rsp_ready),
    .l3_snp_rsp_wb    (l3_snp_rsp_wb),
    .l3_snp_rsp_evict (l3_snp_rsp_evict),
    .l3_snp_rsp_data  (l3_snp_rsp_data)
  );

  // =========================================================================
  //  Snoop slices and SLC banks  (generate loop i = 0..3)
  // =========================================================================
  generate
    for (i = 0; i < 4; i++) begin : gen_slice_bank

      snoop_slice #(
        .L3_ID      (L3_PORT),
        .GPU_ID     (GPU_PORT),
        .ADDR_W     (ADDR_W),
        .LINE_BYTES (LINE_BYTES),
        .DATA_W     (DATA_W),
        .ID_W       (ID_W)
      ) u_slice (
        .clk                         (clk),
        .rst_n                       (rst_n),
        .x_req_valid                 (b_req_valid[i]),
        .x_req_ready                 (b_req_ready[i]),
        .x_req_write                 (b_req_write[i]),
        .x_req_addr                  (b_req_addr[i]),
        .x_req_wdata                 (b_req_wdata[i]),
        .x_req_wstrb                 (b_req_wstrb[i]),
        .x_req_id                    (b_req_id[i]),
        .x_l3_clean_eviction_notice  (b_l3_clean_eviction_notice_req[i]),
        .x_rsp_valid                 (b_rsp_valid[i]),
        .x_rsp_ready                 (b_rsp_ready[i]),
        .x_rsp_write                 (b_rsp_write[i]),
        .x_rsp_rdata                 (b_rsp_rdata[i]),
        .x_rsp_id                    (b_rsp_id[i]),
        .snp_req_valid               (s_snp_req_valid[i]),
        .snp_req_ready               (s_snp_req_ready[i]),
        .snp_req_addr                (s_snp_req_addr[i]),
        .snp_req_write               (s_snp_req_write[i]),
        .snp_req_wstrb               (s_snp_req_wstrb[i]),
        .snp_rsp_valid               (s_snp_rsp_valid[i]),
        .snp_rsp_ready               (s_snp_rsp_ready[i]),
        .snp_rsp_wb                  (s_snp_rsp_wb),
        .snp_rsp_evict               (s_snp_rsp_evict),
        .snp_rsp_data                (s_snp_rsp_data),
        .b_req_valid                 (sl_req_valid[i]),
        .b_req_ready                 (sl_req_ready[i]),
        .b_req_write                 (sl_req_write[i]),
        .b_req_addr                  (sl_req_addr[i]),
        .b_req_wdata                 (sl_req_wdata[i]),
        .b_req_wstrb                 (sl_req_wstrb[i]),
        .b_req_id                    (sl_req_id[i]),
        .b_rsp_valid                 (sl_rsp_valid[i]),
        .b_rsp_ready                 (sl_rsp_ready[i]),
        .b_rsp_write                 (sl_rsp_write[i]),
        .b_rsp_rdata                 (sl_rsp_rdata[i]),
        .b_rsp_id                    (sl_rsp_id[i])
      );

      slc_bank #(
        .ADDR_W     (ADDR_W),
        .LINE_BYTES (LINE_BYTES),
        .DATA_W     (DATA_W),
        .ID_W       (ID_W)
      ) u_bank (
        .clk          (clk),
        .rst_n        (rst_n),
        .req_valid    (sl_req_valid[i]),
        .req_ready    (sl_req_ready[i]),
        .req_write    (sl_req_write[i]),
        .req_addr     (sl_req_addr[i]),
        .req_wdata    (sl_req_wdata[i]),
        .req_wstrb    (sl_req_wstrb[i]),
        .req_id       (sl_req_id[i]),
        .rsp_valid    (sl_rsp_valid[i]),
        .rsp_ready    (sl_rsp_ready[i]),
        .rsp_write    (sl_rsp_write[i]),
        .rsp_rdata    (sl_rsp_rdata[i]),
        .rsp_id       (sl_rsp_id[i]),
        .mem_req_valid(dram_req_valid[i]),
        .mem_req_ready(dram_req_ready[i]),
        .mem_req_write(dram_req_write[i]),
        .mem_req_addr (dram_req_addr[i]),
        .mem_req_wdata(dram_req_wdata[i]),
        .mem_rsp_valid(dram_rsp_valid[i]),
        .mem_rsp_ready(dram_rsp_ready[i]),
        .mem_rsp_rdata(dram_rsp_rdata[i])
      );

    end
  endgenerate

endmodule
