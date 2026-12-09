//slc bank

module slc_bank #(
  parameter int ADDR_W      = 32,
  parameter int LINE_BYTES  = 64,                 // 64B line
  parameter int DATA_W      = LINE_BYTES*8,       // 512 bits, one beat per line
  parameter int WAYS        = 4,
  parameter int SETS        = 64,                 // sets per bank
  parameter int ID_W        = 4                   // requester / transaction ID
) (
  input  logic                  clk,
  input  logic                  rst_n,            // synchronous, active-low

  // ---------------- Request channel (from crossbar) ----------------
  input  logic                  req_valid,
  output logic                  req_ready, //asserted when in Idle state
  input  logic                  req_write,        // 1 = write, 0 = read
  input  logic [ADDR_W-1:0]     req_addr,         // full address; bank bits already decoded upstream
  input  logic [DATA_W-1:0]     req_wdata,        // write data (full line)
  input  logic [LINE_BYTES-1:0] req_wstrb,        // byte enables (partial writes)
  input  logic [ID_W-1:0]       req_id,

  // ---------------- Response channel (to crossbar) ----------------
  output logic                  rsp_valid,
  input  logic                  rsp_ready,
  output logic                  rsp_write,        // 1 = write ack, 0 = read data
  output logic [DATA_W-1:0]     rsp_rdata,        // read data (full line)
  output logic [ID_W-1:0]       rsp_id,

  // ---------------- Memory request (to DRAM model) ----------------
  output logic                  mem_req_valid,
  input  logic                  mem_req_ready,
  output logic                  mem_req_write,    // 1 = writeback, 0 = line fill
  output logic [ADDR_W-1:0]     mem_req_addr,     // line-aligned address //when in writeback, it'll be tag
  output logic [DATA_W-1:0]     mem_req_wdata,    // dirty victim line

  // ---------------- Memory response (from DRAM model) ----------------
  input  logic                  mem_rsp_valid,
  output logic                  mem_rsp_ready,
  input  logic [DATA_W-1:0]     mem_rsp_rdata     // fill data
);
  
  //                        ---> if(miss and dirty) writeback
  //general fsm idea: idle |							|(if writeback_complete)
  //                        ----> if (miss and clean) refill --> (if refill_complete) refill_done --> response state (when output handshake occurs (crossbar samples the response in the current cycle, go back to idle state in next cycle and wait for the cpu to send next req);
  
 
  
  //Design Phases
  
  //Phase 1: Control signals required for next phases: hit_detected victim_way_comb (on a miss, computed instantly). To send to the memory (on a miss): tag+index (of victim_way) if writeback (or) addr_reg (tag+index) if only refill.  
  
  /*
  Arrays: tag, valid, dirty, data per set × way, and 3 PLRU bits per set.
  Hit detection: compare against all 4 ways in parallel to get hit and hit_way.
  Victim selection: first invalid way, otherwise the PLRU victim.
  PLRU update: on every hit and every fill, set the bits to point away from the way that was accessed.
  */
  
  //1. array declaration
  //blocks required --> declaration : tag[set][way], valid[set][way],data[set][way],dirty[set][way]
  logic [17:0] tag [SETS-1:0] [WAYS-1:0]; //64 sets, with 4 ways in each set
  logic valid [SETS-1:0] [WAYS-1:0];
  
   //fsm declaration
  typedef enum logic [3:0] {Idle, Pre_Lookup, Lookup, Lookup_Done, Writeback, Refill_Req, Refill_Wait, Refill_Done, Response} state;
  state c_state,n_state;
  
  logic dirty[SETS-1:0][WAYS-1:0]; //dirty[set][way]
  
  logic write_reg;
  logic [ADDR_W-1:0] addr_reg;
  logic [LINE_BYTES-1:0] wstrb_reg;
  logic [ID_W-1:0] id_reg;
  logic [DATA_W-1:0] w_data_reg;
  
  //update the abpve declared reg on every successfull input handshake
  //the below sequential block can be clock gated. we can enable the clock only when req channel handshake will occur:
  //clk_en = req_valid && req_ready
  logic req_channel_clk_en, req_channel_clk_gate;
  assign req_channel_clk_en = req_valid && req_ready;
  CLKGATE_X1 u_icg_req (.CK(clk), .E(req_channel_clk_en), .GCK(req_channel_clk_gate));

  always_ff @(posedge req_channel_clk_gate) begin      //the reg are updated every time we encounter an input handshake
    w_data_reg<=req_wdata; //stores the data to be written
    write_reg<=req_write; //stores whether read/write operation
    addr_reg<=req_addr; //stores the addr of the target line
    wstrb_reg<=req_wstrb; //stores the strobe signal, which indicates, whuch bytes to update
    id_reg<=req_id; //stores id of the req
  end
  
  
  
  
  //2. hit detection
  logic hit_detected;
  logic [1:0] hit_way;
  logic [$clog2(SETS)-1:0] set_in,set_reg;
  logic [17:0] tag_in,tag_reg;
  
  logic [SETS-1:0] set_one_hot_vector;
  assign set_in = addr_reg[13:8];
  assign tag_in = addr_reg[31:14];
  
  //set_reg and tag_reg updated during lookup state. this is to reduce the fanout of addr_reg
  logic set_tag_update_clk_en, set_tag_update_clk_gate;
  assign set_tag_update_clk_en = c_state==Lookup;
  CLKGATE_X1 u_icg_set_tag_update (.CK(clk), .E(set_tag_update_clk_en), .GCK(set_tag_update_clk_gate));
  always_ff @(posedge set_tag_update_clk_gate) begin
    set_reg<=addr_reg[13:8];
    tag_reg<=addr_reg[31:14];
  end


  //go with the one_hot_set_vector approach you used in the snoop_slice emthod.
  //use the addr_reg just to drive the 64 bit one hot vector and not every single set in the comparisoon logic
  always_ff @(posedge clk) begin
    if(!rst_n) set_one_hot_vector<=0;
    //create the one hot 64 bit vector at cycle x when handshake occurs on the rwq side.
    //when in lookup state, the set_one_htot_vector would've been updated.
    else if(req_valid && req_ready) set_one_hot_vector[req_addr[13:8]]<=1;
    else if(c_state==Lookup) set_one_hot_vector<=0; //due to an additional state, 'Pre-Lookup', clear off the set_one_hot vector when in lookup_state.
  end
  
  logic [17:0] tag_temp [WAYS-1:0];
  logic [WAYS-1:0] valid_temp ;
  
  //the below two reg will be updated in the "pre_lookup" state. in the pre lookup state, the and-or reduction logic of the tag_temp and valid_temp will be carried out and this logic will now be rmeoved from the critical path (between set_one_hot_vector and hit_detected_reg)
  logic [17:0] tag_temp_reg [WAYS-1:0];
  logic [WAYS-1:0] valid_temp_reg;

  always_ff @(posedge clk) begin
    if(!rst_n) valid_temp_reg<=0;
    else if(c_state==Pre_Lookup) begin
      for(int i=0;i<WAYS;i++) begin
        valid_temp_reg[i]<=valid_temp[i];
        tag_temp_reg[i]<=tag_temp[i];
      end
    end
  end
  //sequential block
  logic [WAYS-1:0] match_way;
  always_comb begin
    hit_detected=0;
    hit_way=0;
    match_way=0;

    for(int i=0;i<WAYS;i++) begin
      tag_temp[i]=0;
      valid_temp[i]=0;
    end

    if(c_state==Pre_Lookup) begin

      for(int i=0;i<SETS;i++) begin
        for(int j=0;j<WAYS;j++) begin
          //when we are in the target set 'i' (set_one_hot_vector[i] will be '1')
          tag_temp[j] = tag_temp[j] | ({18{set_one_hot_vector[i]}} & tag[i][j]);
          valid_temp[j] = valid_temp[j] | (set_one_hot_vector[i] && valid[i][j]);
        end
      end
    end

    else if(c_state==Lookup) begin
      for(int i=0;i<WAYS;i++) begin
       match_way[i] = valid_temp_reg[i] && (tag_temp_reg[i]==tag_in); 
      end
      hit_detected = |match_way[(WAYS-1):(WAYS>>1)] || |match_way[(WAYS>>1)-1:0];
      //hit_way
      if(|match_way[(WAYS-1):(WAYS>>1)]) hit_way = {1'b1,~match_way[WAYS>>1]};
      else hit_way = {1'b0,~match_way[0]}; 
    end
  end
  
  logic [$clog2(WAYS)-1:0] hit_way_reg;
  logic hit_detected_reg;

  always_ff @(posedge clk) begin
    if(!rst_n) begin
      hit_way_reg<=0;
      hit_detected_reg<=0;
    end
    else begin
      hit_way_reg<=hit_way;
      hit_detected_reg<=hit_detected;
    end
  end
  
  //3. victim selection --> comptued when in idle state and miss detected (c_state==idle && (req_valid && req_ready) && ~hit_detected).
  
  //for plru --> N-way, N-1 access bits
  logic [2:0] tree_nodes [SETS-1:0]; //tree_nodes[0] = root node
  //on every access, during hit or during refill, update the access nodes. 
  
  //for each set, during eveyr access, miss or hit, i will know the victim way
  
  logic [1:0] victim_way_reg; //sequential victim way reg for each set (this is updated every time miss detected when input handshake occurs)
  logic [1:0] victim_way_comb; //computed combinationally
  logic [1:0] access_way,access_way_reg; //during hits, it is equal hit_way (or) victim_way during miss. on evry access to the set, the nodes of the set are updated, they are pointer away from the acecssed way
  
  localparam n_level=$clog2(WAYS);
  
  //3.1 sequential block to update the tree nodes
  logic direction_seq;
  logic [2:0] node_seq;
  logic [5:0] target_set;
  
  //access_valid to a set during hit or durign refill
  

  //reason for the this modification
  //timing violation existed plru_set_reg and mem_req_addr_reg due to high fanout on the plru_set_reg path
  //the reason: in the plru update logic, plru_set_reg were driving the three bits (tree_nodes) of each set
  //the solution: create plru_set_reg as a one hot vector and use addr_reg only to assert the ith bit of the one ht vector indicating set 'i' is the target set for the current access
  //in the plru nodes update logc, run a nested for loop searching for the sets. when found a target set 'j' and plru_access_valid, update the tree_nodes of the set 'j'
  logic [SETS-1:0] plru_set_reg;
  always_ff @(posedge clk) begin
    if(!rst_n) plru_set_reg<=0;
    else if(c_state==Lookup) plru_set_reg[addr_reg[13:8]]<=1;
    else if(rsp_valid && rsp_ready) plru_set_reg<=0;
  end

  assign access_way = (hit_detected_reg) ? hit_way_reg : victim_way_reg;
  //assign target_set = set_reg;
  
  logic plru_access_valid;
  assign plru_access_valid = (hit_detected_reg) || (mem_rsp_valid && mem_rsp_ready);

  //sequential block to store the access_way_reg
  always_ff @(posedge clk) begin
    if(!rst_n) access_way_reg<=0;
    else if(c_state==Lookup_Done) access_way_reg<=access_way; //update this only when handshake occurs on the req channel
  end
  
  //sequential block --> updating the tree nodes of the set (pointing them away from the currently accessed way), this update happens on every access to the set (during hits/refill)
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      direction_seq=0;
      node_seq=0;
    end
    else begin
      for(int j=0;j<SETS;j++) begin
        if(plru_set_reg[j] && plru_access_valid) begin
          node_seq=0;
          for(int i=0;i<n_level;i++) begin
            direction_seq = access_way[n_level-1-i];
            //point the node away from accessed way
            tree_nodes[j][node_seq]<=~direction_seq;
            if(direction_seq) node_seq=(node_seq<<1)+2;
            else node_seq = (node_seq<<1)+1;
          end
        end
      end
    end
  end
  
  //3.1.1 --> finding plru victim way
  logic [1:0] plru_victim_way;
  logic direction_comb;
  logic [1:0] node_comb;
  always_comb begin
    plru_victim_way=0;
    direction_comb=0;
    node_comb=0;
    
    if(c_state==Lookup) begin
      direction_comb=0;
      node_comb=0;
      for(int i=0;i<n_level;i++) begin
        direction_comb = tree_nodes[set_in][node_comb];
        plru_victim_way[n_level-1-i] = direction_comb;
        if(direction_comb) node_comb=(node_comb<<1)+2;
        else node_comb = (node_comb<<1)+1;
      end
    end
  end
  
  
  //3.2 comb logic --> finding victim way (victim way found only when miss detected) (for each set, we need to find victim way and preserve it).
  logic invalid_way_found;
  logic [1:0] invalid_way;
  logic [WAYS-1:0] invalid_way_detect,invalid_way_one_hot;
  always_comb begin
    
    //the computed victim_way_comb will be used for udpating the victim way for the particular set everytime when miss detected. 
    //during refill, the rfill can happen at the corresponding victim_way_comb for that set, as indicated from: victim_way[addr_reg[13:8]]; //addr_reg --> addr of the line that resulted in a miss. This is updated at cycle x when input handshake occurs
    victim_way_comb = victim_way_reg;
    invalid_way_found=0;
    invalid_way=0;
    invalid_way_detect=0;
    invalid_way_one_hot=0;
    //when input handshake occurs and when miss detected
    //first search for invalid ways
    if(c_state==Lookup) begin
      for(int i=0;i<4;i++) begin
        invalid_way_detect[i] = ~valid[set_in][i];
      end   
      invalid_way_found = |invalid_way_detect;
      invalid_way_one_hot = invalid_way_detect & ((~invalid_way_detect)+1);
      for(int i=0;i<WAYS;i++) if(invalid_way_one_hot[i]) invalid_way=i;
      victim_way_comb = (invalid_way_found) ? invalid_way : plru_victim_way;
    end
  end  
  
  //3.3 victim way update
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      victim_way_reg<=0;
    end
    else begin
      victim_way_reg<=victim_way_comb;  //this is updated on every miss, when input handshake occurs
    end
  end
    
  
  
  //Phase 2: FSM
  
  //Key milestones in this phase:
  //1.dirty bit update
  //2. fsm
  
  //Idle --> Writeback(on miss and dirty victim) (miss && dirty[set_in][victim_way_comb])
  //			| (after writeback is done (mem_resp_valid)
  //|___> Refill (on miss and clean victim (~dirty[set_in][victim_way_comb]) --> refill_done(afetr mem produces refill line) --> response (slc bank produces response and waits for crossbar to sample it (rsp_valid && rsp_ready) needs to occur, only then, transition to idle and be ready to accept next req from cpu
  
  logic write_hit;
  assign write_hit = hit_detected_reg && write_reg; 

  //sequential block to update the valid and tag
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<SETS;i++) begin
        for(int j=0;j<WAYS;j++) begin
          valid[i][j]<=0;
        end
      end
    end
    
    else begin
      //valid and tag bits updated only during refill and when peripheral issued a read request
      if(mem_rsp_ready && mem_rsp_valid) begin
        valid[set_reg][victim_way_reg]<=1;
      end
    end
  end

  //sequential logic to update the tag array. the clock for this block is enabled only when mem_rsp channel handshake occurs
  logic tag_clk_en,tag_clk_gate;
  assign tag_clk_en = mem_rsp_valid && mem_rsp_ready;
  CLKGATE_X1 u_icg_tag (.CK(clk), .E(tag_clk_en), .GCK(tag_clk_gate));

  always_ff @(posedge tag_clk_gate) begin
    tag[set_reg][victim_way_reg]<=tag_reg;
  end



  logic write_hit_reg;
  always_ff @(posedge clk) begin
    if(!rst_n) write_hit_reg<=0;
    else write_hit_reg<=write_hit;
  end

  logic dirty_bit_assert,write_after_refill;

  always_ff @(posedge clk) begin
    if(!rst_n) write_after_refill<=0;
    else if(n_state==Refill_Done && write_reg) write_after_refill<=1;
    else write_after_refill<=0;
  end
  logic [$clog2(SETS)-1:0] dirty_bit_set;
  logic [$clog2(WAYS)-1:0] dirty_bit_way;
  logic dirty_bit_clear;

  assign dirty_bit_set = addr_reg[13:8];
  assign dirty_bit_way = access_way_reg;
  assign dirty_bit_assert = write_hit_reg || (write_after_refill); //(write_after_refill) asserted in cycle x+1 when in refill_done state
  assign dirty_bit_clear = mem_req_valid && mem_req_ready;
  always_ff @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<SETS;i++) begin
        for(int j=0;j<WAYS;j++) dirty[i][j]<=0;
      end
    end
    else begin
      if(dirty_bit_assert) dirty[dirty_bit_set][dirty_bit_way]<=1;
      else if(dirty_bit_clear) dirty[dirty_bit_set][dirty_bit_way]<=0;
    end
  end

  

  //instanting the data_array_block
  //wr_en asserted when:
  //1. req_valid && req_ready && hit_detected && req_write --> wdata=input wdata ; write_set=addr_in and write_way=hit_way
  //2. mem_rsp_valid && mem_rsp_ready --> wdata =mem_rsp_data --> wrie_set=addr_reg, write_way=access_way_reg
  //3. c_state==Refill_Done && write_reg --> wdata=wdata_reg --> write_set = addr_reg, write_way=access_way_reg

  //read:
  //rd_set --> addr_reg (read happens only in writeback (sending dirty data to memory, w read the dirty data array) or during response) 
  //rd_way --> access_way_reg (during eriteback, access_way_reg = victim_way_comb) (during response, if hit, access_way_reg=hit_way else access_way_reg=victim_way+comb)
  
  logic data_array_wr_en;
  logic [$clog2(SETS)-1:0] data_array_wr_set, data_array_rd_set;
  logic [$clog2(WAYS)-1:0] data_array_wr_way, data_array_rd_way;
  logic [DATA_W-1:0] data_array_wdata, data_array_rd_data;
  logic [LINE_BYTES-1:0] data_array_wstrb;
  
  assign data_array_wr_en = (write_hit_reg) || (c_state==Refill_Wait && mem_rsp_valid) || (c_state==Refill_Done && write_reg);
  assign data_array_wr_set = set_reg;
  assign data_array_wr_way = access_way_reg;
  assign data_array_wdata =(c_state==Refill_Wait && mem_rsp_valid) ? mem_rsp_rdata : w_data_reg;
  assign data_array_wstrb = (c_state==Refill_Wait && mem_rsp_valid) ? {LINE_BYTES{1'b1}} : wstrb_reg;

  //read logic --> data read from data_array during writeback or during response
  //during writeback(happens during miss) --> access_way_reg = victim_way_comb
  //during repsonse: if read-Miss, access_way_reg=victim_way_comb, else, if hit, access_way_reg = hit_way
  assign data_array_rd_way = access_way_reg;
  assign data_array_rd_set = set_reg;

  slc_data_array dut_data_array 
  (.clk(clk),
   .wr_en(data_array_wr_en),
   .wr_set(data_array_wr_set),
   .wr_way(data_array_wr_way),
   .wr_data(data_array_wdata),
   .wr_strb(data_array_wstrb),
   
   .rd_set(data_array_rd_set),
   .rd_way(data_array_rd_way),
   .rd_data(data_array_rd_data));
  //FSM operation
  
  //sequential block, to udpate the c_state
  always_ff @(posedge clk) begin
    if(!rst_n) begin c_state<=Idle; end
    else begin c_state<=n_state; end
  end
  
  //state transition
  always_comb begin
    n_state=c_state; //to avoid latches
    
    case(c_state)
      Idle: begin
        n_state = (req_valid && req_ready) ? Pre_Lookup : Idle; 
      end
      
      Pre_Lookup: n_state=Lookup;

      Lookup: begin
        n_state=Lookup_Done;
      end

      Lookup_Done: begin
        if(hit_detected_reg) n_state=Response;
        //when miss detected, if dirty victim, go to Writeback state or go to Refill state
        else n_state=(dirty_miss) ? Writeback : Refill_Req;
      end

      Writeback: begin
        //for this design, we are assuming that, when handshake occurs on the mem_req channel, the writeback is over.
        //but, in real designs, we need to have a seperate signal/control signal that tells us if the writeback is indeed over (some control signal).
        n_state=(mem_req_valid && mem_req_ready) ? Refill_Req : Writeback;
      end
      
      Refill_Req: begin
        //when handshake occurs on the mem req channel, transition to refill_wait and wait for dram to produce the refill line
        n_state = (mem_req_valid && mem_req_ready) ? Refill_Wait : Refill_Req;
      end
      
      Refill_Wait: begin
        //when handshake occurs on the mem response channel, transition to refill_done state. 
        n_state = (mem_rsp_valid && mem_rsp_ready) ? Refill_Done : Refill_Wait;
      end
      
      Refill_Done: begin
        n_state=Response;
      end
      
      Response: begin
        //wait for handshake to occur on the response channel (bank --> crossbar interconnect) and only then transition back to Idle state
        n_state = (rsp_valid && rsp_ready) ? Idle : Response;
      end

      default: n_state=Idle;
    endcase
  end
  
  
  
  
  //Output signals
  //1. to decouple the mem_req_addr_reg from the comb hit path, i use the registered hit_deetcetd_reg and compute the conditon for the dirty miss and update the mem_req_Addr_reg accordingly depending on dirty miss or n_state==Refill_Req

  //2.1in the prev design, the mem_req_addr_reg was using tag[set_reg][victim_way_reg] to select the correct tag when dirty_miss has been detected
  //2.2this created huge fanout on the set_reg, as it needed to drive the select line for every single tag bit in the set

  //2.3to avoid, i go with the one hot vector approach that I have been using
  logic [SETS-1:0] set_one_hot_vector_phase2;
  always_ff @(posedge clk) begin
    if(!rst_n) set_one_hot_vector_phase2<=0;
    else if(req_valid && req_ready) set_one_hot_vector_phase2[req_addr[13:8]]<=1;
    else if(rsp_valid && rsp_ready) set_one_hot_vector_phase2<=0;
  end

  logic [17:0] tag_temp_1 [WAYS-1:0];
  logic [17:0] target_tag_mem_req_addr;

  logic [WAYS-1:0] dirty_set_reg,dirty_set_comb;
  always_comb begin
    target_tag_mem_req_addr=0;
    dirty_set_comb=0;
    for(int i=0;i<WAYS;i++) tag_temp_1[i]=0;

    //comotue the dirty_set_comb --> WAYS bit vectir indicating the status of each way in the set (this approach removes the expensive lookup logic that existed with dirty[set_reg][victim_way_reg])
    if(c_state==Lookup) begin
      for(int i=0;i<SETS;i++) begin
        for(int j=0;j<WAYS;j++) begin
          //when reached target set, update the dirty bit of the corresponding way
          dirty_set_comb[j] = dirty_set_comb[j] | (dirty[i][j] && set_one_hot_vector[i]);
        end
      end
    end
    //since, tag_temp_1 is required only for dirty_miss, we can compute it in lookup_done
    if(c_state==Lookup_Done) begin
      for(int i=0;i<SETS;i++) begin
        for(int j=0;j<WAYS;j++) begin
          tag_temp_1[j] = tag_temp_1[j] | ({18{set_one_hot_vector_phase2[i]}} & tag[i][j]);
        end
      end
    end
    
    //when dirty_miss detected,fetch the corresponding tag from the victim_way in the temporailry created tag_temp_1 unpacked array
    target_tag_mem_req_addr = tag_temp_1[victim_way_reg];
  end

  //now, update the dirty_set_reg
  always_ff @(posedge clk) begin
    if(!rst_n) dirty_set_reg<=0;
    else  dirty_set_reg<=dirty_set_comb; //dirty_set_comb computed in Lookup state, so, in Lookup_Done state, dirty_set_reg will anyways be updated
  end

  logic dirty_miss; 
  assign dirty_miss = (c_state==Lookup_Done) && ~hit_detected_reg && dirty_set_reg[victim_way_reg];

  logic [ADDR_W-1:0] mem_req_addr_reg;

  always_ff @(posedge clk) begin
    //if(!rst_n) mem_req_addr_reg<=0;
    if(dirty_miss) mem_req_addr_reg<={target_tag_mem_req_addr,set_reg,addr_reg[7:6],6'b0};
    else if(n_state==Refill_Req) mem_req_addr_reg<={{tag_reg,set_reg,addr_reg[7:6]},6'b0};
  end

  //Req Channel
  assign req_ready = c_state==Idle;
  
  
  //Response channel (SLC Bank --> Interconnect Crossbar)
  assign rsp_valid = c_state==Response;
  assign rsp_write = c_state==Response ? write_reg : 0;
  
  //when in in Response state and read req 
  assign rsp_rdata = data_array_rd_data;
  
  assign rsp_id = (c_state==Response) ? id_reg : 0; 
  
  
  
  //Mem Req Channel
  assign mem_req_valid = c_state==Writeback || c_state==Refill_Req;
  assign mem_req_write = c_state==Writeback;
  //the main difference in the address between dirty victim line (during writeback) and the refill line(during refill) is only the tag, the index (set+bank) and offset bits remain the same
  assign mem_req_addr = mem_req_addr_reg;
  assign mem_req_wdata = data_array_rd_data;
  
  
  //Mem resp channel
  assign mem_rsp_ready = c_state==Refill_Wait;

endmodule
