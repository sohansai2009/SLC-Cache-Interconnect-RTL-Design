// Code your design here


module snoop_slice #(parameter int L3_ID = 2,
                     parameter int GPU_ID = 3,
                     parameter int ADDR_W     = 32,
                     parameter int LINE_BYTES = 64,
                     parameter int DATA_W     = LINE_BYTES*8,     // 512
                     parameter int ID_W       = 4,                 // bank's req_id width; carries the source peripheral index
                     parameter int NUM_SETS = 16,
                     parameter int NUM_WAYS = 4
                    )

  ( //Global Ports
    input logic clk,
    input logic rst_n, //synchronous, active-low
    
    //Crossbar Request (X-bar --> Slice) (contains the metadata of the peripherals request
    input logic x_req_valid,
    output logic x_req_ready,
    //when handshake occurs (x_req_valid && x_req_ready), store the metadata in the registers. When snoop hit, we can send the metadata of the peripheral req to the L3 from these registers, or, if snoop_filter miss, we can send to the slc bank itself from these registers
    input logic x_req_write,
    input logic [ADDR_W-1:0] x_req_addr,
    input logic [DATA_W-1:0] x_req_wdata,
    input logic [LINE_BYTES-1:0] x_req_wstrb,
    input logic [ID_W-1:0] x_req_id,
    input logic x_l3_clean_eviction_notice, //asserted by the crossbar output, when, the crossbar is granting access to L3 and L3 senda a clean eviction notice
    
    
    //Crossbar Response (Slice --> X_bar)
    output logic x_rsp_valid, //asserted when in slc_rsp state
    input logic x_rsp_ready,
    //the below values/output signals are driven from the registers which store the response data from the bank, when we are in SLC_WAIT state
    output logic x_rsp_write,
    output logic [DATA_W-1:0] x_rsp_rdata,
    output logic [ID_W-1:0] x_rsp_id,
    
    
    //L3 Snoop Request
    output logic snp_req_valid, //asserted when in snp_req state
    input logic snp_req_ready,
    //drive these signals from the regsietrs which are updated when the handshake occurs at the x-bar and the slice (x_req_valid && x_req_ready)
    output logic [ADDR_W-1:0] snp_req_addr,
    output logic snp_req_write,
    output logic [LINE_BYTES-1:0] snp_req_wstrb,
    
    //L3 snoop response
    input logic snp_rsp_valid,
    output logic snp_rsp_ready,
    input logic snp_rsp_wb,     //snp_rsp_wb==1 --> writeback needs to happen
    input logic snp_rsp_evict,  //snp_rsp_evict==1 --> L3 eviction notice; invalidate snoop filter copy
    input logic [DATA_W-1:0] snp_rsp_data,
    
    
    //Bank Request (Slice --> Bank)
    //two scenarios:
    //1. wb --> b_req_valid=1, b_req_write=1
    //2. fwd'ng peripheral req --> from the registers which are updated on the input handshake (x_req_valid && x_req_ready)
    output logic b_req_valid,
    input logic b_req_ready,
    output logic b_req_write, 
    output logic [ADDR_W-1:0] b_req_addr,
    output logic [DATA_W-1:0] b_req_wdata,
    output logic [LINE_BYTES-1:0] b_req_wstrb,
    output logic [ID_W-1:0] b_req_id,
    
    
    //Bank Response (Bank --> Slice)
    input logic b_rsp_valid,
    output logic b_rsp_ready,
    input logic b_rsp_write,
    input logic [DATA_W-1:0] b_rsp_rdata,
    input logic [ID_W-1:0] b_rsp_id );
  
  
  
  
  //Phase 1: Reg declaration and Update
  //three set of reg
  
  //1. sampled on input handshske (x_req_valid && x_req_ready)
  logic x_req_write_reg;
  logic [ADDR_W-1:0] x_req_addr_reg;
  logic [DATA_W-1:0] x_req_wdata_reg;
  logic [LINE_BYTES-1:0] x_req_wstrb_reg;
  logic [ID_W-1:0] x_req_id_reg;
  logic x_l3_clean_eviction_notice_reg;
  
  
  //2. sampled on the snoop rsp channel (when snp_rsp_valid && snp_rsp_ready occurs)
  logic snp_rsp_wb_reg;
  logic [DATA_W-1:0] snp_rsp_data_reg;
  
  //3. sampled on bank response handshake (b_rsp_valid and b_rsp_ready), when in slc_wait state
  logic b_rsp_write_reg;
  logic [DATA_W-1:0] b_rsp_rdata_reg;
  logic [ID_W-1:0] b_rsp_id_reg;
  
  
  //Reg update
  
  //1.sampled on the input handshake (x bar and slice)
  logic x_req_clk_en,x_req_clk_gate;
  assign x_req_clk_en = x_req_valid && x_req_ready;
  CLKGATE_X1 u_icg_x_req (.CK(clk), .E(x_req_clk_en), .GCK(x_req_clk_gate));
  always_ff @(posedge x_req_clk_gate) begin
    x_req_write_reg<=x_req_write;
    x_req_addr_reg<=x_req_addr;
    x_req_wdata_reg<=x_req_wdata;
    x_req_wstrb_reg<=x_req_wstrb;
    x_req_id_reg<=x_req_id;
    x_l3_clean_eviction_notice_reg<=x_l3_clean_eviction_notice;
  end
  
  //2. sampled on the snoop rsp channel
  logic snp_rsp_clk_en,snp_rsp_clk_gate;
  assign snp_rsp_clk_en = snp_rsp_valid && snp_rsp_ready;
  CLKGATE_X1 u_icg_snp_rsp (.CK(clk), .E(snp_rsp_clk_en), .GCK(snp_rsp_clk_gate));

  always_ff @(posedge snp_rsp_clk_gate) begin
    snp_rsp_wb_reg<=snp_rsp_wb;
    snp_rsp_data_reg<=snp_rsp_data;
  end
  
  //3. sampled on bank response channel
  logic b_rsp_clk_en,b_rsp_clk_gate;
  assign b_rsp_clk_en = b_rsp_valid && b_rsp_ready;
  CLKGATE_X1 u_icg_b_rsp (.CK(clk), .E(b_rsp_clk_en), .GCK(b_rsp_clk_gate));
  always_ff @(posedge b_rsp_clk_gate) begin
    b_rsp_write_reg<=b_rsp_write;
    b_rsp_rdata_reg<=b_rsp_rdata;
    b_rsp_id_reg<=b_rsp_id;
  end
  
  
  
  
  //Phase 2: Snoop Filter
  //snoop slice will contain --> 16 sets, 4 way each and 64B lines (width of each line)
  //addr breakdown --> addr[5:0] --> offset, addr[7:6] --> bank, addr[11:8] --> set, addr[31:12] --> tag
  logic [19:0] tag [NUM_SETS-1:0] [NUM_WAYS-1:0]; //tag [sets][ways]
  logic valid [NUM_SETS-1:0] [NUM_WAYS-1:0];
  
  //Phase 2.1 --> tag and valid bits update
  //three rules
  //1. assert valid bit when handshake occurs on the resp channel, for periph l3 and it is not a write req, it is a read req
  //2. de-assert when other peripheral issues a write req to that same line. de-asert at the time when handshake occurs on the snoop response channel and gpu periph issues a write req
  //3. when l3 issues a wrireback req to the slc, via the req channel, then, clear of the valid bit when handhsake occurs on the resp channel
  
  logic [$clog2(NUM_SETS)-1:0] set_sf_update;
  logic [$clog2(NUM_WAYS)-1:0] way_sf_update;
  
  assign set_sf_update = x_req_addr_reg[11:8];
  assign way_sf_update = (snoop_hit_reg) ? hit_way_reg : victim_way_reg;
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<NUM_SETS;i++) begin
        for(int j=0;j<NUM_WAYS;j++) begin
          //tag[i][j]<=0;
          valid[i][j]<=0;
        end
      end
    end
    
    else begin
      //1. when the slice notified about a clean eviction from l3, invalidate the entry only when hit detected (snoop_hit_reg)
      if(c_state==Lookup_Completed && snoop_hit_reg && (x_req_id_reg==L3_ID) && x_l3_clean_eviction_notice_reg) begin
        valid[set_sf_update][hit_way_reg]<=0;
      end

      //2. valid bit updated when handshake occurs on the slc_resp side and when periph is l3 
     else if(x_rsp_valid && x_rsp_ready && (x_rsp_id==L3_ID) && ~x_l3_clean_eviction_notice_reg) begin
        //when handshake occurs at rthe crossbar - slice response channel and when periph is L3
        //1. assert valid bit only when L3 is issuing a read req
        //2. when l3 is issuing a write req, de-assert the valid bit (as write req from l3 means writeback)
        valid[set_sf_update][way_sf_update]<=(x_rsp_write)?0:1;
      end
      
      //2. when snoop response handshake occurs and when gpu issues a write req to the slc bank (or) L3 issues an eviction notice via the snoop response channel, our snoop filter will also invalidate it's copy
      //imp_note: when snoop response channel handshake occurs, no need to check if req is from gpu because, we wil take the snoop path only when req received from GPU and snoop_hit detected
      if(snp_rsp_valid && snp_rsp_ready && ( x_req_write_reg || snp_rsp_evict)) begin
        //when handshake occurs on the snp_rsp channel and when req is from gpu periph and it is a write req, or when L3 sends eviction notice
        valid[set_sf_update][way_sf_update]<=0;
      end
    end
  end
  
  
  //tag_update logic --> happens only when handshake occurs at the x-bar's response channel and the requesting peripheral is L3
  logic tag_update_en,tag_update_clk_gate;
  assign tag_update_en = (x_rsp_valid && x_rsp_ready && (x_rsp_id==L3_ID) && ~x_rsp_write && ~x_l3_clean_eviction_notice_reg);
  CLKGATE_X1 u_icg_tag_update (.CK(clk), .E(tag_update_en), .GCK(tag_update_clk_gate));

  always_ff @(posedge tag_update_clk_gate) begin
    tag[set_sf_update][way_sf_update]<=x_req_addr_reg[31:12];
  end


  
  
  //Phase 2.2 --> snoop filter lookup
  logic snoop_hit_comb,snoop_hit_reg;
  
  logic [$clog2(NUM_WAYS)-1:0] hit_way_reg,hit_way_comb,victim_way_comb,victim_way_reg;
  logic [$clog2(NUM_WAYS)-1:0] invalid_victim_way, plru_victim_way;
  
  logic [NUM_WAYS-2:0] plru_nodes [NUM_SETS-1:0];
  
  
  
  //2.2.1 snoop filter lookup when handhake occurs on the req channel (between x_bar and slice)
  //improved design: to reduce high fanout on the x_addr_reg signal, we compute the target set at the same time when x_req_valid && x_req_ready handshake occurs and then update the 16 bit one hot vector accordingly
  //this vector is only updated when handshake occurs

  //then we loop over the sets and the ways, and, find the hit_way based on this one hot vector.

  //since the critical path is failing due to high fanout of x_req_addr_reg, we resovle it by computing the target set at the req channel ahdnshake and store it in the form of a one hot vector
  //then, to determine the hit/miss, rather than using x_req_addr_reg to drive the logic to detect hit or miss, we use this one hot vector
  //in this way, the x_way_addr just needs to drive NUM_SETS flops
  logic [NUM_SETS-1:0] set_vector_one_hot;

  always_ff @(posedge clk) begin
    if(!rst_n) set_vector_one_hot<=0;
    else if(x_req_valid && x_req_ready) set_vector_one_hot[x_req_addr[11:8]]<=1;
    else if(x_rsp_valid && x_rsp_ready) set_vector_one_hot<=0;
  end


  logic [19:0] tag_temp [NUM_WAYS-1:0];
  logic [NUM_WAYS-1:0] valid_temp;
  logic [NUM_WAYS-1:0] match_way;
  
  always_comb begin
    snoop_hit_comb=0;
    hit_way_comb=0;
    valid_temp=0;
    match_way=0;
    for(int i=0;i<NUM_WAYS;i++) tag_temp[i]=0;
    //valid_temp && tag_temp update
    for(int i=0;i<NUM_SETS;i++) begin
      for(int j=0;j<NUM_WAYS;j++) begin
        //target_set==i --> valid[i][j]==1 and set_one_vector_one_hot[i]==1 => i is the target set
        valid_temp[j] =valid_temp[j] |  (valid[i][j] && set_vector_one_hot[i]);
        tag_temp[j] = tag_temp[j] | (tag[i][j] & {20{set_vector_one_hot[i]}}); //when set_vector_one_hot[i] is asserted, we are in the target set
      end
    end


    if(c_state==Lookup) begin
      //when input handshake occurs on the req channel
      //lookup happens when:
      //1. req received from GPU
      //2. req received from L3, only to identify the hit way when L3 issues a writeback req
      for(int i=0;i<NUM_WAYS;i++) begin
        match_way[i] = (valid_temp[i] && (tag_temp[i]==x_req_addr_reg[31:12]));
      end

      snoop_hit_comb = |match_way[(NUM_WAYS-1):NUM_WAYS>>1] || |match_way[(NUM_WAYS>>1)-1 : 0]; //when matchign way detected
      /*for(int i=0;i<NUM_WAYS;i++) begin
        if(match_way[i]) hit_way_comb=i;
      end*/

      if(|match_way[(NUM_WAYS-1) : (NUM_WAYS>>1)]) hit_way_comb = match_way[NUM_WAYS-1] ? NUM_WAYS-1 : NUM_WAYS>>1;
      else hit_way_comb = match_way[(NUM_WAYS>>1)-1] ? (NUM_WAYS>>1)-1 : 0;
    end
  end
  
  
  //sequential update
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      hit_way_reg<=0;
      snoop_hit_reg<=0;
    end
    else if(c_state==Lookup) begin
      hit_way_reg<=hit_way_comb;
      snoop_hit_reg<=snoop_hit_comb;
    end

    else if(c_state==Idle) snoop_hit_reg<=0;
  end
  
  
    
  //PLRU Update
  //plru nodes updated on every access to the set: req_hit from coherent peripherals (x_req_id == L3_ID or ==GPU_ID_) (or) when refill occurs for l3 read req (when handshake occurs on the rsp channel
  
  
  logic plru_update;
  localparam num_levels=$clog2(NUM_WAYS);
  
  //most important rule : snoop filter updated only hen:
  //1. snoop hit detected, for gpu/l3 req
  //2. when snoop miss, then only on refill for L3, the plru is updated
  
  //most important note: snoop filter is only to main coherence with respect to the L3, thats it, no other peripheral.
  //
  assign plru_update = (snoop_hit_reg) || ((c_state==SLC_Resp) && (x_rsp_id==L3_ID) && (~x_rsp_write) && ~x_l3_clean_eviction_notice_reg);
  
  logic [$clog2(NUM_SETS)-1:0] target_set;
  logic [$clog2(NUM_WAYS)-1:0] target_way;
  
  
  //target_set can be comptued from x_req_addr or x_req_addr_reg
  assign target_set = x_req_addr_reg[11:8];
  
  //snoop_hit_comb ==1, means, the periph, l3 or gpu, encoutnered a snoop hit.
  //snoop_hit_comb==0 means, we are past the idle state.
  //when past the idle state, the next scenario when w eupdate the plru is when we are in slc_rsp state and when handhsake occurs and sendign read req resposne to L3 periph, need to check if the snoop_hit detected durign the lookup
  //even if snoop_hit==0, it means, no snoop hit detected for the l3 req
  assign target_way = (snoop_hit_reg) ? hit_way_reg : victim_way_reg;
  
  //sequential logic

  int direction_seq,node_seq;
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<NUM_SETS;i++) begin
        plru_nodes[i]<=0;
      end
      direction_seq=0;
      node_seq=0;
    end
    else begin
      if(plru_update) begin
        direction_seq=0;
        node_seq=0;
        for(int i=0;i<$clog2(NUM_WAYS);i++) begin
          direction_seq = target_way[$clog2(NUM_WAYS)-1-i];
          plru_nodes[target_set][node_seq]<=~direction_seq;
          if(direction_seq) node_seq = (node_seq<<1) + 2;
          else node_seq=(node_seq<<1)+1;
        end
      end
    end
  end
  
  
  
  //plru victim logic --> vcitim computed at the same time when req ahndshake occurs and miss detected
  logic [$clog2(NUM_SETS)-1:0] victim_sel_set;
  
  //assign victim_sel_set = (x_req_valid && x_req_ready && ((x_req_id==GPU_ID || x_req_id==L3_ID)) && ~snoop_hit_comb) ? x_req_addr[11:8] : 0;
  assign victim_sel_set = x_req_addr_reg[11:8];
  int dir_comb,node_comb;
  always_comb begin
    plru_victim_way=0;
    dir_comb=0;
    node_comb=0;
    for(int i=0;i<$clog2(NUM_WAYS);i++) begin
      dir_comb = plru_nodes[victim_sel_set][node_comb];
      plru_victim_way[$clog2(NUM_WAYS)-1-i] = dir_comb;
      
      if(dir_comb) node_comb = (node_comb<<1)+2;
      else node_comb=(node_comb<<1)+1;
    end
  end
  
  
  
  //victim way selection
  logic invalid_way_found;
  logic [NUM_WAYS-1:0] invalid_ways_packed_vector, invalid_way_one_hot_vector;
  always_comb begin
    victim_way_comb=victim_way_reg;
    invalid_victim_way=0;
    invalid_way_found=0;
    invalid_ways_packed_vector=0;
    invalid_way_one_hot_vector=0;
    //on req handhsake and snoop filter miss, find thhe victim way
    for(int i=0;i<NUM_WAYS;i++) begin
      invalid_ways_packed_vector[i] = ~valid[x_req_addr_reg[11:8]][i];
    end
    invalid_way_found = |invalid_ways_packed_vector;
    invalid_way_one_hot_vector = (invalid_ways_packed_vector) & ((~invalid_ways_packed_vector)+1);
    for(int i=0;i<NUM_WAYS;i++) if(invalid_way_one_hot_vector[i]) invalid_victim_way=i;
    victim_way_comb = (invalid_way_found) ? invalid_victim_way : plru_victim_way;
  end
  
  //sequential blcok
  always_ff @(posedge clk) begin
    if(!rst_n) victim_way_reg<=0;
    else if(c_state==Lookup) victim_way_reg<=victim_way_comb;
  end
  
  
  
  
  //Phase 3: FSM
  
  typedef enum logic [3:0] {Idle, Lookup, Lookup_Completed, Snoop_Req, Snoop_Wait, WB_Req, WB_Wait, SLC_Req, SLC_Wait, SLC_Resp} state;
  state c_state,n_state;

  
  always_ff @(posedge clk) begin
    if(!rst_n) begin c_state<=Idle; end
    else begin c_state<=n_state; end
  end
  
  //n_state logic
  always_comb begin
    n_state=c_state;
    case(c_state)
      Idle : n_state = (x_req_valid && x_req_ready) ? Lookup : Idle;
      Lookup: n_state = Lookup_Completed;
      Lookup_Completed: begin
        if(snoop_hit_reg && (x_req_id_reg==GPU_ID)) n_state=Snoop_Req;
        //transition to SLC_Resp from Lookup_Completed once you receive a 'clean_eviction_notice' from L3
        else if((x_req_id_reg==L3_ID) && x_l3_clean_eviction_notice_reg) n_state=SLC_Resp;
        else n_state=SLC_Req;
      end
      Snoop_Req: n_state = (snp_req_valid && snp_req_ready) ? Snoop_Wait : Snoop_Req;
      Snoop_Wait: n_state = (snp_rsp_valid && snp_rsp_ready) ? ((snp_rsp_wb) ? WB_Req : SLC_Req) : Snoop_Wait;
      WB_Req: n_state = (b_req_valid && b_req_ready) ? WB_Wait : WB_Req;
      WB_Wait: n_state = (b_rsp_valid && b_rsp_ready) ? SLC_Req: WB_Wait;
      SLC_Req: n_state = (b_req_valid && b_req_ready) ? SLC_Wait : SLC_Req;
      SLC_Wait: n_state = (b_rsp_valid && b_rsp_ready) ? SLC_Resp : SLC_Wait;
      SLC_Resp: n_state = (x_rsp_valid && x_rsp_ready) ? Idle: SLC_Resp;
    endcase
  end
  
  //Phase 3.1
  //output signals
  
  logic [DATA_W-1:0] b_wdata_reg;
  logic wb_req_true;
  logic periph_req_true;
  assign periph_req_true = n_state==SLC_Req;
  assign wb_req_true = (snp_rsp_valid && snp_rsp_ready && snp_rsp_wb); //load dirty data when handshake occurs on snoop_response channel and l3 sends a writeback request
  
  always_ff @(posedge clk) begin
   // if(!rst_n) b_wdata_reg<=0;
    //idea: as long as b_req_valid is true and b_req_w
    if(wb_req_true) b_wdata_reg<=snp_rsp_data;  //the wb data is sampled once when current state is snoop_wait and n_state will eb WB-Req
    else if(periph_req_true) b_wdata_reg<=x_req_wdata_reg;
  end


  
  //3.1.1 --> Req Channel (X Bar --> Slice)
  assign x_req_ready = c_state==Idle;
  
  
  //3.1.2 --> Rsp Channel (Slice --> X-bar)
  assign x_rsp_valid = c_state==SLC_Resp;
  assign x_rsp_write = ~x_l3_clean_eviction_notice_reg && b_rsp_write_reg;
  assign x_rsp_rdata = b_rsp_rdata_reg;
  assign x_rsp_id = (x_l3_clean_eviction_notice_reg) ? L3_ID: b_rsp_id_reg;
  
  //3.1.3 --> Snoop Req Channel
  assign snp_req_valid = c_state==Snoop_Req;
  assign snp_req_addr = x_req_addr_reg;
  assign snp_req_write = x_req_write_reg;
  assign snp_req_wstrb = x_req_wstrb_reg;
  
  //3.1.4 --> Snoop Rsp Channe;
  assign snp_rsp_ready = c_state==Snoop_Wait;
  
  //3.1.5 --> slice --> abnk req channel
  assign b_req_valid = c_state==SLC_Req || c_state==WB_Req;
  assign b_req_addr = x_req_addr_reg;
  assign b_req_write  = c_state==WB_Req || x_req_write_reg;
  //when in wb_req state, meaning, we are writing back thedirty line from l3, hence, b_req_wdata = snp_rsp_data
  
  //when in WB_Req state, the bank should receive the snp data as sampled in the snoop_wait state, when the snp_rsp_valid and snp_rsp_ready ahdnshake occurs
  assign b_req_wdata = b_wdata_reg;
  
  //write storeb signal, when in WB_req state, we need to write back the entire line, hence, write strobe is all 1's indicating, all the 64. Bytes need to be updated
  assign b_req_wstrb = c_state==WB_Req ? ({LINE_BYTES{1'b1}}) : x_req_wstrb_reg;
  assign b_req_id = c_state==WB_Req ? L3_ID : x_req_id_reg;
  
  
  //3.1.6 --> bank--> Slice resp channel --> slcie waiting for resposne from Bank when in SLC_Wait or WB_Wait state
  assign b_rsp_ready = c_state==SLC_Wait || c_state==WB_Wait;
  
      
    
    
endmodule
  

      
  
        
      
      
        
        
  
  
  
    
    
    
    
    
    
    
    
