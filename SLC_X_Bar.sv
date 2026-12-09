// Code your design here


//Note: the crossbar sits between the peripherals and the snoop slices.There is one snoop slice per bank, hence, N_Banks also represents N_Banks. Each of the b_* port conencts to the snoop slice and forwards it to the bank
module SLC_X_Bar #(
  parameter int N_PERIPH   = 4,
  parameter int N_BANKS    = 4,
  parameter int ADDR_W     = 32,
  parameter int LINE_BYTES = 64,
  parameter int DATA_W     = LINE_BYTES*8,     // 512
  parameter int ID_W       = 4                 // bank's req_id width; carries the source peripheral index
) (
  input  logic                                 clk,
  input  logic                                 rst_n,       // synchronous, active-low

  // ================= Peripheral side (N_PERIPH masters) =================
  // Request channel: peripheral -> crossbar
  input  logic [N_PERIPH-1:0]                  p_req_valid,
  output logic [N_PERIPH-1:0]                  p_req_ready,
  input  logic [N_PERIPH-1:0]                  p_req_write,
  input  logic [N_PERIPH-1:0][ADDR_W-1:0]      p_req_addr,  // bank select = addr[7:6]
  input  logic [N_PERIPH-1:0][DATA_W-1:0]      p_req_wdata,
  input  logic [N_PERIPH-1:0][LINE_BYTES-1:0]  p_req_wstrb,
  input logic p_l3_clean_eviction_notice_req,

  // Response channel: crossbar -> peripheral
  output logic [N_PERIPH-1:0]                  p_rsp_valid,
  input  logic [N_PERIPH-1:0]                  p_rsp_ready,
  output logic [N_PERIPH-1:0]                  p_rsp_write,
  output logic [N_PERIPH-1:0][DATA_W-1:0]      p_rsp_rdata,

  // ================= Bank side (N_BANKS SLC banks) =================
  // Request channel: crossbar -> bank   (connects to slc_bank req_* ports)
  output logic [N_BANKS-1:0]                   b_req_valid,
  input  logic [N_BANKS-1:0]                   b_req_ready,
  output logic [N_BANKS-1:0]                   b_req_write,
  output logic [N_BANKS-1:0][ADDR_W-1:0]       b_req_addr,
  output logic [N_BANKS-1:0][DATA_W-1:0]       b_req_wdata,
  output logic [N_BANKS-1:0][LINE_BYTES-1:0]   b_req_wstrb,
  output logic [N_BANKS-1:0][ID_W-1:0]         b_req_id,    // = index of the source peripheral
  output logic [N_BANKS-1:0] b_l3_clean_eviction_notice_req, //send a clean evcition notice from L3 to bank[i], provided, bank'i' is granting access to l3

  // Response channel: bank -> crossbar  (connects to slc_bank rsp_* ports)
  input  logic [N_BANKS-1:0]                   b_rsp_valid,
  output logic [N_BANKS-1:0]                   b_rsp_ready,
  input  logic [N_BANKS-1:0]                   b_rsp_write,
  input  logic [N_BANKS-1:0][DATA_W-1:0]       b_rsp_rdata,
  input  logic [N_BANKS-1:0][ID_W-1:0]         b_rsp_id     // tells the crossbar which peripheral to return to
);
  
  
  //Phase 1: Req Channel Logic
  //inputs --> from peripheral
  //outputs --> to banks
  
  //idea: maintain a req vector for each bank --> each bit 'i' corresponds to a peripehal. bit 'i' assetred when peirpheral having a valid
  // req_vector --> N bit (N--> Number of Peripherals)
  //request and wants to acecss that bank. ex: req_bank0[i] = periph_valid[i] && periphd_i_bank_sel==0;
  //grant evctor for each bank that indicates for which peripheral is it granting access
  //x_bar ready tor eceive from the peripehral only when it's target bank is ready and is granting it access
  
  
  //1.1declaration of req,gnt,lock,last_gnt,ptr 
  
  logic [N_PERIPH-1:0] req [N_BANKS-1:0];
  
  logic [N_PERIPH-1:0] gnt [N_BANKS-1:0];
  logic [N_PERIPH-1:0] last_gnt [N_BANKS-1:0];
  logic [N_PERIPH-1:0] last_served [N_BANKS-1:0]; //updated last served during gnt lock release of the target bank
  logic [N_PERIPH-1:0] mask [N_BANKS-1:0];
  logic [N_PERIPH-1:0] mask_req [N_BANKS-1:0];
  logic [N_PERIPH-1:0] final_mask [N_BANKS-1:0];

  logic [N_BANKS-1:0] gnt_lock;
  logic [N_BANKS-1:0] gnt_lock_release;
  
  
  //declaration logic:
  //loop through each peripheral and identify their target bank. then, req[periph][bank]=1;
  
  logic [$clog2(N_BANKS)-1:0] target_bank [N_PERIPH-1:0]; //[1:0] target_bank [3:0] will be helpful in deciding the logic for the ready signal. each peripheral 'i' will see ready signal when gnt[target_bank[i]][i]=1 and ready[target_bank[i]]
  
  
  //to keep track of outstanding req per peripheral --> idea: each peirpheral can have atmost one outstanding request
  
  //1.2 outstanding vector logic for each periph and the req vector logic for each bank
  logic [N_PERIPH-1:0] outstanding; //outstanding[i]==1 --> ith periph req is outstanding
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<N_PERIPH;i++) outstanding[i]<=0;
    end
    
    else begin
      for(int i=0;i<N_PERIPH;i++) begin
        //outstanding bit for periph 'i' asserted at cycle x when input handshake occurs at that peripheral
        if(p_req_valid[i] && p_req_ready[i]) outstanding[i]<=1;
        else if(p_rsp_valid[i] && p_rsp_ready[i]) outstanding[i]<=0;
      end
    end
  end
  
  
  always_comb begin
    for(int i=0;i<N_PERIPH;i++) target_bank[i]=0;
    
    for(int i=0;i<N_BANKS;i++) begin
      req[i]=0;
    end
    
    if(|p_req_valid) begin //when atleast one valid periph requesting
    	for(int i=0;i<N_PERIPH;i++) begin
          //idea: get the target bank for each periph and assert the corresponding bit in the req vector for each bank
          target_bank[i] = p_req_addr[i][7:6];
          req[target_bank[i]][i]=p_req_valid[i] && ~outstanding[i]; //req by peripheral 'i' to a bank 'target_bank[i]' is considered valid only when no outstanding req by same peripheral
        end
    end
  end
  
  
  //1.3 gnt lock release and gnt lock logic for each bank
  //now, the gnt lock release and gnt lock. these are defined for each bank
  //gnt lock release for bank 'i' assetred when req channel handshake occurs at that bank
  
  //gnt lock release
  always_comb begin
    for(int i=0;i<N_BANKS;i++) begin
      gnt_lock_release[i] = (~b_req_valid[i] || b_req_ready[i]); //gnt lock released for bank 'i' when it is not receiving valid data or it is ready
    end
  end
  
  //gnt lock logic for each bank
  //asserted when bank[i] is receiving valid data but gnt_lock_release[i]==0
  
  always_ff @(posedge clk) begin
      if(!rst_n) begin
        gnt_lock<=0;
      end
    else begin
      for(int i=0;i<N_BANKS;i++) begin
        if(gnt_lock_release[i]) gnt_lock[i]<=0;
        else if(b_req_valid[i]) gnt_lock[i]<=1;
      end
    end
  end
  
  
  //last_gnt and ptr update for each bank/
  //update the pointer for each bank when at cycle x, gnt_lock_release[bank]==1
  
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<N_BANKS;i++) begin
        last_gnt[i]<=0;
        last_served[i]<=0;
      end
    end
    else begin
      for(int i=0;i<N_BANKS;i++) begin
        last_gnt[i]<=gnt[i];
        
        if(b_req_valid[i] && b_req_ready[i]) last_served[i]<=gnt[i]; //update last served vector only when valid req from granted peripheral has been sampeld by the bank
      end
    end
  end
  
  
  //1.4 Grant Logic
  logic [$clog2(N_BANKS):0] i_gnt_temp;

  logic [N_PERIPH-1:0] gnt_masked [N_BANKS-1:0]; //computed from gnt_mask
  logic [N_PERIPH-1:0] gnt_unmasked [N_BANKS-1:0]; //computed from req
  always_comb begin
    for(i_gnt_temp=0;i_gnt_temp<N_BANKS;i_gnt_temp++) begin
      gnt[i_gnt_temp]=last_gnt[i_gnt_temp];
      mask[i_gnt_temp]=0;
      gnt_masked[i_gnt_temp]=0;
      gnt_unmasked[i_gnt_temp]=0;
      if(~gnt_lock[i_gnt_temp]) begin
        //for i'th bank when lock is not asserted
        gnt[i_gnt_temp]=0;
        mask[i_gnt_temp]= (~(last_served[i_gnt_temp] | (last_served[i_gnt_temp]-1))) & req[i_gnt_temp];
        //idea: compute two grants in parallel
        //from masked signal(gnt_masked) and from req(gnt_unmasked)
        //use |mask_req as a select signal for the final grant mux.
        gnt_masked[i_gnt_temp] = mask[i_gnt_temp] & (~(mask[i_gnt_temp])+1);
        gnt_unmasked[i_gnt_temp] = req[i_gnt_temp] & (~(req[i_gnt_temp])+1);
        gnt[i_gnt_temp] = |(mask[i_gnt_temp]) ? gnt_masked[i_gnt_temp]:gnt_unmasked[i_gnt_temp];
      end
    end
  end
  
  
  
  //1.5 req channel signals
  
  
  //ready signal
  always_comb begin
    p_req_ready=0;
    
    for(int i=0;i<N_PERIPH;i++) begin
      //cross bar ready to accept request from peripheral 'i' when it's target bank (target_bank[i]) is granting it access and is ready
      p_req_ready[i] = b_req_ready[target_bank[i]] && gnt[target_bank[i]][i];
    end
  end
  
  
  //bank side
  //each bank will be seeing valid data when the periph that it is granting access to is having valid data to send
  
  always_comb begin
    b_req_valid=0;
    b_req_write=0;
    b_req_addr=0;
    b_req_wdata=0;
    b_req_wstrb=0;
    b_req_id=0;
    b_l3_clean_eviction_notice_req=0;
    for(int i=0;i<N_BANKS;i++) begin
      //idea: each bank will rceeive valid request in:
      //1. ~gnt_lock at that bank --> if any one bit in the req vector is assetred. because, when gnt lock released, any peripheral that is requesting access to that bank is a valid request.
      //2. when gnt locked, issue a valid request to bank[i] as long as last_gnt peripheral is issuing a valid request |(last_gnt[i] & p_req_valid). 

      if(~gnt_lock[i]) b_req_valid[i] = |req[i];
      else b_req_valid[i] = |(last_gnt[i] & p_req_valid); //when the last_gnt_peripheral: 4'b0100, is requesting access: p_req_valid=4'b1100
      for(int j=0;j<N_PERIPH;j++) begin
        if(gnt[i][j]) begin
          //when bank 'i' is granting access to periph'j'
         // b_req_valid[i]=p_req_valid[j]; //valid req sent to bank 'i' only if valid periph(periph 'j' to which bank 'i' is granting access) is having a valid request
          b_req_write[i] = p_req_write[j];
          b_req_addr[i] = p_req_addr[j];
          b_req_wdata[i] = p_req_wdata[j];
          b_req_wstrb[i] = p_req_wstrb[j];
          b_req_id[i]=j; //bank i is granting access to periph j, hence, the req_id for bank i will be periph 'j'
          //send clean eviction notice to slice 'i' only when L3 is being granted access at slice 'i'
          if(j==2) b_l3_clean_eviction_notice_req[i] = p_l3_clean_eviction_notice_req;
          else b_l3_clean_eviction_notice_req[i]=0;
        end
      end
    end
  end
  
  
  
  //Phase 2: Response Channel Logic
  
  
  //Bank side --> the crossbar ready to accept response from bank 'i' when the periph j is ready. to identify the target periph for each bank, you need to look at b_rsp_id
  
  
  //response channel logic
  logic [$clog2(N_PERIPH)-1:0] target_periph;
  always_comb begin
    b_rsp_ready=0;
    target_periph=0;
    p_rsp_valid=0;
    p_rsp_write=0;
    p_rsp_rdata=0;
    
    //bank side
    for(int i=0;i<N_BANKS;i++) begin

      //compute the target periph for each bank 'i' based on the b_rsp_id signal for each bank 'i'
      target_periph = b_rsp_id[i];
      
      //ith bank will see the ready signal whrn it's target periph is ready
      b_rsp_ready[i] = p_rsp_ready[target_periph];
    end
    
    
    //periph side
    for(int i=0;i<N_BANKS;i++) begin      
      //the response channel from the bank'i' will also carry the target periph
      target_periph = b_rsp_id[i];
      if(b_rsp_valid[i]) begin //only when response from bank 'i' is valid
        //idea: if any bank 'i' sends a valid response, then, the target peripheral(target_periph) for that bank 'i' will receive the valid response
        p_rsp_valid[target_periph] = b_rsp_valid[i];
        p_rsp_write[target_periph] = b_rsp_write[i];
        p_rsp_rdata[target_periph] = b_rsp_rdata[i]; //idea: Bank 'i' will be sending read data to 'target_periph' only when target_periph has issued a read request to that bank
      end
    end
  end
endmodule
