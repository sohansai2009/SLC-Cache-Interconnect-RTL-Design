//Note: This is just the req channel skid buffer. it sits on the req channel between the peripheral and the x-bar. it's duty is to receuve the req from the peripehral and send to the x-bar.

module req_skid_buffer #
(parameter int ADDR_W=32,
 parameter int LINE_BYTES=64,
 parameter int DATA_W = 64*8
)
(input logic clk,rst_n,
//req channel ports
input logic req_valid,
output logic req_ready, //skid buffer ready to accept req (when not full)
input logic req_write,
input logic [ADDR_W-1:0] req_addr,
input logic [DATA_W-1:0] req_wdata,
input logic [LINE_BYTES-1:0] req_wstrb,
input logic clean_eviction_notice, //only driven for L3 peripheral; 0 for all others

//outputs (to be sent to x-bar)
output logic x_req_valid,
input logic x_req_ready, //x-bar ready to accept req from skid buffer
output logic x_req_write,
output logic [ADDR_W-1:0] x_req_addr,
output logic [DATA_W-1:0] x_req_wdata,
output logic [LINE_BYTES-1:0] x_req_wstrb,
output logic x_clean_eviction_notice,

// kill interface: invalidate a matching write-back slot (L3 only; tie wb_kill=0 for others)
//L3 produces the kill signal per slot. it'll keep track of the orde rin which it issued the req to the skid buffer when (l3_req_valid && l3_req_ready(asserted when te skid buffer is not full)) and pop on l3_x-bar_accepted

input logic main_kill,
input logic skid_kill
);


//skid buffer declaration (main slot and skid slot)
logic main_req_valid,skid_req_valid;
logic main_req_write,skid_req_write;
logic main_clean_eviction_notice,skid_clean_eviction_notice;
logic [ADDR_W-1:0] main_req_addr,skid_req_addr;
logic [DATA_W-1:0] main_req_wdata,skid_req_wdata;
logic [LINE_BYTES-1:0] main_req_wstrb,skid_req_wstrb;

// tag+index comparison — ignore byte-offset bits
localparam int OFFSET_W = $clog2(LINE_BYTES);

//confirm the main/skid slot holds the line to be killed only when:
//1. l3 issues a kill request
//2. the main/skid slot is holding valid data
//3. the corresponding slot is holding a wb_req to that line (_req_write==1)
wire kill_main_match = main_kill && main_req_valid && main_req_write;
wire kill_skid_match = skid_kill && skid_req_valid && skid_req_write;

// --- Valid bits: reset-controlled ---
always_ff @(posedge clk) begin
    if (!rst_n) begin
        main_req_valid <= 0;
        skid_req_valid <= 0;
    end
    else if (main_kill || skid_kill) begin
        // kill cycle: only invalidate matching slots.
        // no promotion and no new req acceptance (req_ready is 0 when wb_kill=1).

        //when l3 issues a wb_kill, but, kill_skid_match is true and kill_main_match is not true, we need to enable the main slot to free up when x bar accest the request.
        //to make sure this happens, free up the main slot when wb_kill is true (and) (kill_main_match is true of x-bar accepts the req)
        if (kill_main_match || (x_req_valid && x_req_ready)) main_req_valid <= 0; 
        if (kill_skid_match) skid_req_valid <= 0;
    end
    else begin
        // idle promotion: if main empty and skid has data, move up unconditionally
        if (~main_req_valid && skid_req_valid) begin
            main_req_valid <= 1;
            skid_req_valid <= 0;
        end
        else begin
            if (req_valid && req_ready) begin
                //when handshake occurs between peirph and skid buffer, if main slot empty (or) handshake occurs between x-bar and the skid buffer, assert the main_req_valid bit
                if (~main_req_valid || (x_req_valid && x_req_ready)) main_req_valid <= 1;
                else if (~skid_req_valid) skid_req_valid <= 1;
            end
            else if (x_req_valid && x_req_ready) begin
                main_req_valid <= 0;
                if (skid_req_valid) begin
                    skid_req_valid <= 0;
                    main_req_valid <= 1;
                end
            end
        end
    end
end

// --- Data/metadata: no reset; rst_n does not reach these flops ---
always_ff @(posedge clk) begin
    if (!(|{skid_kill,main_kill})) begin
        // idle promotion: main empty, skid has data — copy skid up
        if (~main_req_valid && skid_req_valid) begin
            main_req_write             <= skid_req_write;
            main_req_addr              <= skid_req_addr;
            main_req_wdata             <= skid_req_wdata;
            main_req_wstrb             <= skid_req_wstrb;
            main_clean_eviction_notice <= skid_clean_eviction_notice;
        end
        else begin
            if (req_valid && req_ready) begin
                if (~main_req_valid || (x_req_valid && x_req_ready)) begin
                    main_req_write             <= req_write;
                    main_req_addr              <= req_addr;
                    main_req_wdata             <= req_wdata;
                    main_req_wstrb             <= req_wstrb;
                    main_clean_eviction_notice <= clean_eviction_notice;
                end
            end
            else if (x_req_valid && x_req_ready) begin
                if (skid_req_valid) begin
                    main_req_write             <= skid_req_write;
                    main_req_addr              <= skid_req_addr;
                    main_req_wdata             <= skid_req_wdata;
                    main_req_wstrb             <= skid_req_wstrb;
                    main_clean_eviction_notice <= skid_clean_eviction_notice;
                end
            end
        end
    end
    // kill cycle: no data updates needed (valid bits handle visibility)
end


//currently, the data in the skid slot is also dependent on the x-bar handshake:
//if(rwq_valid && req_ready && x_req_valid && x_req_ready)
//|
//|
//else if(req_valid && req_ready)


//since, skid valid logic anwyays depends on the x-bar handshake and data in skid slot is sampled/processed only when skid_req_valid==1, the data stored in the skid slot when skid_req_valid==0 is completely ignored

//so, store the incomign valid req data to the skid slot as long as req_valid && ~skid_req_valid 

always_ff @(posedge clk) begin
    if(req_valid && ~skid_req_valid) begin
        skid_req_write             <= req_write;
        skid_req_addr              <= req_addr;
        skid_req_wdata             <= req_wdata;
        skid_req_wstrb             <= req_wstrb;
        skid_clean_eviction_notice <= clean_eviction_notice;
    end
end
//handshake signals
assign req_ready = ~skid_req_valid && ~(|{skid_kill,main_kill}); //deassert during kill to prevent new req acceptance

assign x_req_valid=main_req_valid;
assign x_req_write=main_req_write;
assign x_req_addr=main_req_addr;
assign x_req_wdata=main_req_wdata;
assign x_req_wstrb             = main_req_wstrb;
assign x_clean_eviction_notice = main_clean_eviction_notice;


endmodule
