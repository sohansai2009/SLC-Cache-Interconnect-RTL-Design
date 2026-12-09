// Code your design here
module snoop_arb #(
  parameter int N_SLICES   = 4,
  parameter int MAX_OUT    = 2,
  parameter int ADDR_W     = 32,
  parameter int LINE_BYTES = 64,
  parameter int DATA_W     = LINE_BYTES*8      // 512
) (
  // Global
  input  logic                                 clk,
  input  logic                                 rst_n,            // synchronous, active-low
  
  //Request Channel : 
  
  // Slice snoop request (slices --> arbiter)
  input  logic [N_SLICES-1:0]                  s_snp_req_valid,
  output logic [N_SLICES-1:0]                  s_snp_req_ready,
  input  logic [N_SLICES-1:0][ADDR_W-1:0]      s_snp_req_addr,
  input  logic [N_SLICES-1:0]                  s_snp_req_write,
  input  logic [N_SLICES-1:0][LINE_BYTES-1:0]  s_snp_req_wstrb,
  // L3 snoop request (arbiter --> L3)
  output logic                                 l3_snp_req_valid,
  input  logic                                 l3_snp_req_ready,
  output logic [ADDR_W-1:0]                    l3_snp_req_addr,
  output logic                                 l3_snp_req_write,
  output logic [LINE_BYTES-1:0]                l3_snp_req_wstrb,
  
  //Response Channel
  // Slice snoop response (arbiter --> slices)
  output logic [N_SLICES-1:0]                  s_snp_rsp_valid,
  input  logic [N_SLICES-1:0]                  s_snp_rsp_ready,
  output logic                                 s_snp_rsp_wb,     // shared across slices
  output logic                                 s_snp_rsp_evict,  // shared across slices
  output logic [DATA_W-1:0]                    s_snp_rsp_data,   // shared across slices

  // L3 snoop response (L3 --> arbiter)
  input  logic                                 l3_snp_rsp_valid,
  output logic                                 l3_snp_rsp_ready,
  input  logic                                 l3_snp_rsp_wb,
  input  logic                                 l3_snp_rsp_evict,
  input  logic [DATA_W-1:0]                    l3_snp_rsp_data
);
  
  //note: in this modified design, the arbiters job is to decide which slcies request go into the buffer. 
  //arbiter ready to accept request from corresponding slcie when it is rganting it access and provided the buf is not full
  //Phase 1: Req Channel
  logic [N_SLICES-1:0] req_l3;
  logic [N_SLICES-1:0] last_gnt_l3,gnt_l3,last_served_l3; //last_served --> remembers the system that was last served access
  logic [$clog2(N_SLICES)-1:0] gnt_idx_l3;
  logic gnt_lock_release_l3, gnt_lock_l3;

  logic [N_SLICES-1:0] mask_l3, mask_req_l3, final_mask_l3;
  
  assign gnt_lock_release_l3 = s_snp_req_valid[gnt_idx_l3] && s_snp_req_ready[gnt_idx_l3];
  
  //gnt lock logic
  always_ff @(posedge clk) begin
    if(!rst_n) gnt_lock_l3<=0;
    else if(gnt_lock_release_l3) gnt_lock_l3<=0;
    //only lock when handshake not occuring at target snoop slice, but, the target snoop slice is having valid request
    else if(s_snp_req_valid[gnt_idx_l3]) gnt_lock_l3<=1;
  end
  
  //Gnt logic
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      last_gnt_l3<=0;
      last_served_l3<=0;
    end
    else begin
      last_gnt_l3<=gnt_l3;
      if(gnt_lock_release_l3) last_served_l3 <= gnt_l3; 

    end
  end
  
  //req signal
  always_comb begin
    req_l3=0;
    
    for(int i=0;i<N_SLICES;i++) begin
      req_l3[i] = s_snp_req_valid[i];
    end
  end
  
  
  //gnt logic
  always_comb begin
    gnt_l3=last_gnt_l3;
    gnt_idx_l3=0;
    mask_l3=0;
    mask_req_l3=0;
    final_mask_l3=0;
    
    if(~gnt_lock_l3) begin

        //when no lock, compute new grant. 
        //faster way to compute gnt without using pointers
        gnt_l3=0;
        mask_l3 = ~(last_served_l3 | (last_served_l3-1));
        mask_req_l3 = mask_l3 & req_l3;
        final_mask_l3 = !(|mask_req_l3) ? req_l3 : mask_req_l3;
        gnt_l3 = (final_mask_l3) & ((~final_mask_l3)+1);
    end
    
    
    for(int i=0;i<N_SLICES;i++) begin
      if(gnt_l3[i]) gnt_idx_l3 = i;
    end
  end
  
  
  //handshake logic
  //ready signal (for slice)
  
  always_comb begin
    s_snp_req_ready=0;
    for(int i=0;i<N_SLICES;i++) begin
      s_snp_req_ready[i] = gnt_l3[i] && ~buf_full;
    end
  end
  
  
  //l3 valid and other metadata logic
  always_comb begin
    l3_snp_req_valid=0;
    l3_snp_req_addr=0;
    l3_snp_req_write=0;
    l3_snp_req_wstrb=0;

    
    //send_rptr != wptr --> means, there is still data left in the buffer to be sent to the l3.
    //send_rptr==wptr --> every entry has been sent to L3
    if(send_rptr!= buf_id_wptr) begin
        //when buf not empty and when not full
        l3_snp_req_valid=1;
    end

    l3_snp_req_addr = buf_addr[send_rptr[$clog2(MAX_OUT)-1:0]];
    l3_snp_req_write = buf_write[send_rptr[$clog2(MAX_OUT)-1:0]];
    l3_snp_req_wstrb = buf_wstrb[send_rptr[$clog2(MAX_OUT)-1:0]];
  end
  
  
  //buffer logic

  //idea: currently, the design is failing to meet timing at 1GHZ. reason --> the path between the snp_req_valid and l3_snp_req_addr is too long.
  //we can break it down by sending the data to l3's req channel via the fifo
  logic [1:0] buf_slice_id [MAX_OUT-1:0];  
  (* keep *) logic [$clog2(MAX_OUT):0] buf_id_wptr;
  (* keep *) logic [$clog2(MAX_OUT):0] buf_addr_wptr;
  (* keep *) logic [$clog2(MAX_OUT):0] buf_wstrb_wptr;
  (* keep *) logic [$clog2(MAX_OUT):0] buf_write_wptr;
  logic [$clog2(MAX_OUT):0] buf_rptr;
  logic [ADDR_W-1:0] buf_addr [MAX_OUT-1:0];
  logic [LINE_BYTES-1:0] buf_wstrb [MAX_OUT-1:0];
  logic buf_write [MAX_OUT-1:0];
  logic clk_en_wptr,gate_clk_wptr;

  //to keep reset synch across the entire itnerconnect block, enable the clock when handshake occurs at snoop req channel (or) when reset asserted
  assign clk_en_wptr = (s_snp_req_valid[gnt_idx_l3] && s_snp_req_ready[gnt_idx_l3]);

  //use the clock gating cell here. 
  CLKGATE_X1 u_icg_wptr (.CK(clk), .E(clk_en_wptr), .GCK(gate_clk_wptr));

  //clock gating applied on sequential blocks that have more number of bits --> efefctive dynamic power is reduced
  always_ff @(posedge gate_clk_wptr) begin
    buf_slice_id[buf_id_wptr[$clog2(MAX_OUT)-1:0]]<=gnt_idx_l3;
    buf_addr[buf_addr_wptr[$clog2(MAX_OUT)-1:0]]<=s_snp_req_addr[gnt_idx_l3];
    buf_wstrb[buf_wstrb_wptr[$clog2(MAX_OUT)-1:0]]<=s_snp_req_wstrb[gnt_idx_l3];
    buf_write[buf_write_wptr[$clog2(MAX_OUT)-1:0]]<=s_snp_req_write[gnt_idx_l3];
  end
  
  //wptr update --> clock gating on wptr is not effective as wptr is only 2 bits wide.
  always_ff @(posedge clk) begin
    if(!rst_n) begin 
      buf_id_wptr<=0;
      buf_addr_wptr<=0;
      buf_wstrb_wptr<=0;
      buf_write_wptr<=0;
    end

    else if (s_snp_req_valid[gnt_idx_l3] && s_snp_req_ready[gnt_idx_l3]) begin
       buf_id_wptr<=buf_id_wptr+1;
       buf_addr_wptr<=buf_addr_wptr+1;
       buf_wstrb_wptr<=buf_wstrb_wptr+1;
       buf_write_wptr<=buf_write_wptr+1;
    end
  end

  
  //on every successfull handshake at the L3's req channel, the send_ptr is incremented. indicating, the metadata at slot send_rptr has been sampled by the L3
  //the full and empty logic still depend on the buf_wptr and buf_rptr values.
  //buf_wptr --> icnrements when slice 'i' was able to succesfully store it's req in the buffer
  //buf_rptr --> incremented when the arbtier routes the repsosne to the slice 'i'

  logic [$clog2(MAX_OUT):0] send_rptr;
  always_ff @(posedge clk) begin
    if(!rst_n) send_rptr<=0;
    else if(l3_snp_req_valid && l3_snp_req_ready) send_rptr<=send_rptr+1;
  end
  //full and empty
  logic buf_full,buf_empty;
  assign buf_full = (buf_id_wptr[$clog2(MAX_OUT)] != buf_rptr[$clog2(MAX_OUT)]) && (buf_id_wptr[$clog2(MAX_OUT)-1:0] == buf_rptr[$clog2(MAX_OUT)-1:0]);
  assign buf_empty = buf_id_wptr==buf_rptr;
  
  
  
  
  //Phase 2: Response Channel
  logic [$clog2(N_SLICES)-1:0] target_slice;
  assign target_slice = buf_slice_id[buf_rptr[$clog2(MAX_OUT)-1:0]];

  always_comb begin
    //it is assumed L3 will send a valid response only when it receievs a valid request, implying, the buffer is not empty
    s_snp_rsp_valid=0; //default to zero and only route valid response to target_slice
    l3_snp_rsp_ready = s_snp_rsp_ready[target_slice]; //arbiter ready to receive response from L3 when the target slice is ready
    //route the response from l3 to the appropriate slice as indicated by buf[rptr]
    s_snp_rsp_valid[target_slice] = l3_snp_rsp_valid;
    s_snp_rsp_wb    = l3_snp_rsp_wb;
    s_snp_rsp_evict = l3_snp_rsp_evict;
    s_snp_rsp_data  = l3_snp_rsp_data;
  end
  
  
  //rptr logic
  always_ff @(posedge clk) begin
    if(!rst_n) buf_rptr<=0;
    //increment read pointer when handshake occurs at the repsonse channel at the slice side
    else if(s_snp_rsp_valid[target_slice] && s_snp_rsp_ready[target_slice]) begin
      buf_rptr<=buf_rptr+1;
    end
  end
  
      
  
  
endmodule
