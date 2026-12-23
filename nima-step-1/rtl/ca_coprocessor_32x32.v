`timescale 1ns/1ps

module ca_coprocessor (
    input wire clk,
    input wire rst_n,
    
    // CPU interface
    input wire        enable,
    input wire [2:0]  funct3,
    input wire [6:0]  funct7,
    input wire [31:0] rs1_data,
    input wire [31:0] rs2_data,
    input wire [11:0] imm,
    output reg [31:0] rd_data,
    output reg        ready,
    
    // Memory interface (serialized 32-bit data bus; assembled into the
    // internal 1024-bit grid by the on-chip serializer/deserializer logic)
    output reg [31:0]   mem_addr,
    output reg [31:0]   mem_wdata,
    input wire [31:0]   mem_rdata,
    output reg          mem_we,
    output reg          mem_re,
    input wire          mem_ready
);

    // ========== Configuration ==========
    localparam SCRATCHPAD_SIZE = 256;
    localparam HISTORY_DEPTH = 8;
    localparam CA_WIDTH = 1024;
    localparam GRID_DIM = 32;
    
    // ========== Instruction Opcodes ==========
    localparam CA_LOAD    = 3'b000;
    localparam CA_STORE   = 3'b001;
    localparam CA_GET     = 3'b010;
    localparam CA_SET     = 3'b011;
    localparam CA_STEP    = 3'b100;
    localparam CA_FIND    = 3'b101;
    localparam CA_COUNT   = 3'b110;
    localparam CA_LIFE    = 3'b111;
    
    // Instruction variants
    wire is_undo = (funct3 == CA_LIFE) && funct7[0];
    wire is_dma_load = (funct3 == CA_LOAD) && funct7[0];
    wire is_dma_store = (funct3 == CA_STORE) && funct7[0];
    wire get_upper = funct7[0];
    wire set_init_mode = funct7[1];
    wire is_sp_to_car = (funct3 == CA_GET) && funct7[2];
    wire is_car_to_sp = (funct3 == CA_SET) && funct7[2];
    wire is_set_2d_rule = (funct3 == CA_STEP) && funct7[3];  // NEW: 2D rule setting
    
    // ========== Registers ==========
    reg [1023:0] CAR;
    
    // ========== Serialized Memory Interface (32-bit external bus) ==========
    // A 1024-bit grid value is transferred as 32 beats of 32 bits across the
    // external pins. `mem_assemble` rebuilds an incoming 1024-bit value from
    // the 32 read beats; `ser_buf` stages an outgoing 1024-bit value that is
    // shifted out one 32-bit word per beat. `mem_beat` counts the beats.
    reg [1023:0] mem_assemble;
    reg [1023:0] ser_buf;
    reg [4:0]    mem_beat;

    // ========== Block RAM Scratchpad ==========
    (* ram_style = "block" *)
    reg [1023:0] scratchpad [0:SCRATCHPAD_SIZE-1];
    
    reg [7:0]    sp_raddr;
    reg [1023:0] sp_rdata;
    reg [7:0]    sp_waddr;
    reg [1023:0] sp_wdata;
    reg          sp_we;
    
    // Synchronous BRAM read (1-cycle latency)
    always @(posedge clk) begin
        sp_rdata <= scratchpad[sp_raddr];
    end
    
    // Synchronous BRAM write
    always @(posedge clk) begin
        if (sp_we)
            scratchpad[sp_waddr] <= sp_wdata;
    end
    
    // ========== History ==========
    reg [1023:0] history [0:HISTORY_DEPTH-1];
    reg [2:0]  history_ptr;
    reg [3:0]  history_count;
    reg [7:0]  rule_reg;
    reg [8:0]  birth_rule;      // NEW: Programmable 2D birth rule (9 bits for neighbor counts 0-8)
    reg [8:0]  survival_rule;   // NEW: Programmable 2D survival rule (9 bits for neighbor counts 0-8)
    reg [15:0] step_counter;
    
    // DMA state
    reg [31:0] dma_addr;
    reg [15:0] dma_length;
    reg [15:0] dma_counter;
    reg        dma_direction;
    reg        dma_req_pending;
    reg        dma_sp_valid;  // BRAM data valid flag for DMA
    
    // ========== State Machine ==========
    reg [3:0] state;
    localparam IDLE         = 3'd0;
    localparam EVOLVE       = 3'd1;
    localparam LIFE_EVOLVE  = 3'd3;
    localparam DMA_XFER     = 3'd4;
    localparam SP_READ_WAIT = 3'd5;
    localparam SP_READ_DONE = 3'd6;
    localparam DMA_WAIT_READ = 3'd7;
    localparam PATTERN_SEARCH_RUN = 4'd8;
    // Serialized memory transfer states (32-bit external bus -> 1024-bit internal)
    localparam MEM_LOAD      = 4'd9;   // CA_LOAD: 32 read beats -> CAR
    localparam MEM_LOAD_DONE = 4'd10;  // finalize CAR load
    localparam MEM_STORE     = 4'd11;  // CA_STORE: CAR -> 32 write beats
    localparam DMA_LOAD_DONE = 4'd12;  // finalize DMA load into scratchpad
    localparam DMA_STORE     = 4'd13;  // DMA store: 32 write beats per word
    
    // ========== 1D CA Evolution ==========
    wire [1023:0] next_car;
    genvar i;
    generate
        for (i = 0; i < 1024; i = i + 1) begin : ca_cells
            wire left   = CAR[(i == 0) ? 1023 : i-1];
            wire center = CAR[i];
            wire right  = CAR[(i == 1023) ? 0 : i+1];
            wire [2:0] neighborhood = {left, center, right};
            assign next_car[i] = rule_reg[neighborhood];
        end
    endgenerate
    
    // ========== 2D Game of Life (Now Programmable!) ==========
    wire [1023:0] life_next;
    genvar life_i;
    generate
        for (life_i = 0; life_i < 1024; life_i = life_i + 1) begin : life_cells
            wire [4:0] x = life_i[4:0];
            wire [4:0] y = life_i[9:5];
            
            wire [4:0] x_left  = (x == 0) ? 31 : x - 1;
            wire [4:0] x_right = (x == 31) ? 0 : x + 1;
            wire [4:0] y_up    = (y == 0) ? 31 : y - 1;
            wire [4:0] y_down  = (y == 31) ? 0 : y + 1;
            
            wire n_nw = CAR[{y_up,   x_left}];
            wire n_n  = CAR[{y_up,   x}];
            wire n_ne = CAR[{y_up,   x_right}];
            wire n_w  = CAR[{y,      x_left}];
            wire n_e  = CAR[{y,      x_right}];
            wire n_sw = CAR[{y_down, x_left}];
            wire n_s  = CAR[{y_down, x}];
            wire n_se = CAR[{y_down, x_right}];
            
            wire [3:0] neighbor_count = n_nw + n_n + n_ne + n_w + n_e + n_sw + n_s + n_se;
            
            // NEW: Programmable totalistic rule lookup
            wire life_born = birth_rule[neighbor_count];
            wire life_survive = survival_rule[neighbor_count];
            assign life_next[life_i] = life_born | (CAR[life_i] & life_survive);
        end
    endgenerate
    
    // ========== Sequential Pattern Search ==========
    reg [31:0] pattern_index;
    reg [31:0] search_pattern;
    reg [9:0] search_index;
    reg [1023:0] search_shift;
    
    // ========== Population Count ==========
    function [10:0] popcount;
        input [1023:0] data;
        integer k;
        begin
            popcount = 0;
            for (k = 0; k < 1024; k = k + 1)
                popcount = popcount + data[k];
        end
    endfunction
    
    // ========== Chunk Read Multiplexer ==========
    reg [31:0] chunk_read;
    always @(*) begin
        case (rs2_data[4:0])
            5'd0:  chunk_read = CAR[31:0];
            5'd1:  chunk_read = CAR[63:32];
            5'd2:  chunk_read = CAR[95:64];
            5'd3:  chunk_read = CAR[127:96];
            5'd4:  chunk_read = CAR[159:128];
            5'd5:  chunk_read = CAR[191:160];
            5'd6:  chunk_read = CAR[223:192];
            5'd7:  chunk_read = CAR[255:224];
            5'd8:  chunk_read = CAR[287:256];
            5'd9:  chunk_read = CAR[319:288];
            5'd10: chunk_read = CAR[351:320];
            5'd11: chunk_read = CAR[383:352];
            5'd12: chunk_read = CAR[415:384];
            5'd13: chunk_read = CAR[447:416];
            5'd14: chunk_read = CAR[479:448];
            5'd15: chunk_read = CAR[511:480];
            5'd16: chunk_read = CAR[543:512];
            5'd17: chunk_read = CAR[575:544];
            5'd18: chunk_read = CAR[607:576];
            5'd19: chunk_read = CAR[639:608];
            5'd20: chunk_read = CAR[671:640];
            5'd21: chunk_read = CAR[703:672];
            5'd22: chunk_read = CAR[735:704];
            5'd23: chunk_read = CAR[767:736];
            5'd24: chunk_read = CAR[799:768];
            5'd25: chunk_read = CAR[831:800];
            5'd26: chunk_read = CAR[863:832];
            5'd27: chunk_read = CAR[895:864];
            5'd28: chunk_read = CAR[927:896];
            5'd29: chunk_read = CAR[959:928];
            5'd30: chunk_read = CAR[991:960];
            5'd31: chunk_read = CAR[1023:992];
        endcase
    end
    
    // ========== Main FSM ==========
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            CAR <= 1024'h0;
            mem_assemble <= 1024'h0;
            ser_buf <= 1024'h0;
            mem_beat <= 5'd0;
            state <= IDLE;
            ready <= 1'b0;
            step_counter <= 16'd0;
            mem_we <= 1'b0;
            mem_re <= 1'b0;
            rd_data <= 32'h0;
            rule_reg <= 8'h0;
            birth_rule <= 9'b000001000;      // NEW: Default to Conway's Game of Life (B3)
            survival_rule <= 9'b000001100;   // NEW: Default to Conway's Game of Life (S23)
            history_ptr <= 3'd0;
            history_count <= 4'd0;
            dma_counter <= 16'd0;
            dma_addr <= 32'h0;
            dma_length <= 16'h0;
            dma_direction <= 1'b0;
            dma_req_pending <= 1'b0;
            dma_sp_valid <= 1'b0;
            sp_raddr <= 8'd0;
            sp_waddr <= 8'd0;
            sp_wdata <= 1024'h0;
            sp_we <= 1'b0;
            pattern_index <= 32'hFFFFFFFF;
            search_pattern <= 32'h0;
            search_index <= 10'd0;
            search_shift <= 1024'h0;
        end else begin
            sp_we <= 1'b0;
            
            case (state)
                IDLE: begin
                    ready <= 1'b0;
                    mem_we <= 1'b0;
                    mem_re <= 1'b0;
                    dma_req_pending <= 1'b0;
                    dma_sp_valid <= 1'b0;
                    
                    if (enable) begin
                        if (is_undo) begin
                            if (history_count > 0) begin
                                history_ptr <= (history_ptr == 0) ? 7 : history_ptr - 1;
                                history_count <= history_count - 1;
                                CAR <= history[(history_ptr == 0) ? 7 : history_ptr - 1];
                            end
                            ready <= 1'b1;
                        end else if (is_set_2d_rule) begin
                            // NEW: Set programmable 2D CA rule
                            // rs1_data[8:0] = birth_rule (which neighbor counts cause birth)
                            // rs1_data[17:9] = survival_rule (which neighbor counts allow survival)
                            birth_rule <= rs1_data[8:0];
                            survival_rule <= rs1_data[17:9];
                            rd_data <= {14'd0, rs1_data[17:0]};
                            ready <= 1'b1;
                        end else if (is_sp_to_car) begin
                            // Start BRAM read - need 2 wait cycles
                            sp_raddr <= rs1_data[7:0];
                            state <= SP_READ_WAIT;
                        end else if (is_car_to_sp) begin
                            sp_waddr <= rs1_data[7:0];
                            sp_wdata <= CAR;
                            sp_we <= 1'b1;
                            ready <= 1'b1;
                        end else if (is_dma_load) begin
                            if (rs2_data[15:0] > SCRATCHPAD_SIZE) begin
                                rd_data <= 32'hFFFFFFFF;
                                ready <= 1'b1;
                            end else begin
                                dma_addr <= rs1_data;
                                dma_length <= rs2_data[15:0];
                                dma_counter <= 16'd0;
                                dma_direction <= 1'b0;
                                dma_req_pending <= 1'b0;
                                dma_sp_valid <= 1'b0;
                                mem_beat <= 5'd0;   // a previous CA_STORE leaves it at 31
                                state <= DMA_XFER;
                            end
                        end else if (is_dma_store) begin
                            if (rs2_data[15:0] > SCRATCHPAD_SIZE) begin
                                rd_data <= 32'hFFFFFFFF;
                                ready <= 1'b1;
                            end else begin
                                dma_addr <= rs1_data;
                                dma_length <= rs2_data[15:0];
                                dma_counter <= 16'd0;
                                dma_direction <= 1'b1;
                                dma_req_pending <= 1'b0;
                                dma_sp_valid <= 1'b0;
                                mem_beat <= 5'd0;   // a previous CA_STORE leaves it at 31
                                state <= DMA_XFER;
                            end
                        end else begin
                            case (funct3)
                                CA_LOAD: begin
                                    mem_addr <= rs1_data;
                                    mem_re <= 1'b1;
                                    mem_beat <= 5'd0;
                                    mem_assemble <= 1024'h0;
                                    state <= MEM_LOAD;
                                end
                                
                                CA_STORE: begin
                                    mem_addr <= rs1_data;
                                    ser_buf <= CAR;
                                    mem_beat <= 5'd0;
                                    mem_wdata <= CAR[31:0];
                                    mem_we <= 1'b1;
                                    state <= MEM_STORE;
                                end
                                
                                CA_GET: begin
                                    rd_data <= chunk_read;
                                    ready <= 1'b1;
                                end
                                
                                CA_SET: begin
                                    if (set_init_mode) begin
                                        CAR <= {992'h0, rs1_data};
                                        history_ptr <= 3'd0;
                                        history_count <= 4'd0;
                                    end else begin
                                        case (rs2_data[4:0])
                                            5'd0:  CAR[31:0]     <= rs1_data;
                                            5'd1:  CAR[63:32]    <= rs1_data;
                                            5'd2:  CAR[95:64]    <= rs1_data;
                                            5'd3:  CAR[127:96]   <= rs1_data;
                                            5'd4:  CAR[159:128]  <= rs1_data;
                                            5'd5:  CAR[191:160]  <= rs1_data;
                                            5'd6:  CAR[223:192]  <= rs1_data;
                                            5'd7:  CAR[255:224]  <= rs1_data;
                                            5'd8:  CAR[287:256]  <= rs1_data;
                                            5'd9:  CAR[319:288]  <= rs1_data;
                                            5'd10: CAR[351:320]  <= rs1_data;
                                            5'd11: CAR[383:352]  <= rs1_data;
                                            5'd12: CAR[415:384]  <= rs1_data;
                                            5'd13: CAR[447:416]  <= rs1_data;
                                            5'd14: CAR[479:448]  <= rs1_data;
                                            5'd15: CAR[511:480]  <= rs1_data;
                                            5'd16: CAR[543:512]  <= rs1_data;
                                            5'd17: CAR[575:544]  <= rs1_data;
                                            5'd18: CAR[607:576]  <= rs1_data;
                                            5'd19: CAR[639:608]  <= rs1_data;
                                            5'd20: CAR[671:640]  <= rs1_data;
                                            5'd21: CAR[703:672]  <= rs1_data;
                                            5'd22: CAR[735:704]  <= rs1_data;
                                            5'd23: CAR[767:736]  <= rs1_data;
                                            5'd24: CAR[799:768]  <= rs1_data;
                                            5'd25: CAR[831:800]  <= rs1_data;
                                            5'd26: CAR[863:832]  <= rs1_data;
                                            5'd27: CAR[895:864]  <= rs1_data;
                                            5'd28: CAR[927:896]  <= rs1_data;
                                            5'd29: CAR[959:928]  <= rs1_data;
                                            5'd30: CAR[991:960]  <= rs1_data;
                                            5'd31: CAR[1023:992] <= rs1_data;
                                        endcase
                                    end
                                    ready <= 1'b1;
                                end
                                
                                CA_STEP: begin
                                    rule_reg <= rs1_data[7:0];
                                    step_counter <= rs2_data[15:0];
                                    if (rs2_data[15:0] != 0) begin
                                        history[history_ptr] <= CAR;
                                        history_ptr <= (history_ptr == 7) ? 0 : history_ptr + 1;
                                        if (history_count < 8)
                                            history_count <= history_count + 1;
                                        state <= EVOLVE;
                                    end else begin
                                        ready <= 1'b1;
                                    end
                                end
                                
                                CA_FIND: begin
                                    search_pattern <= rs1_data;
                                    search_index <= 10'd0;
                                    search_shift <= CAR;
                                    state <= PATTERN_SEARCH_RUN;
                                end
                                
                                CA_COUNT: begin
                                    rd_data <= {21'd0, popcount(CAR)};
                                    ready <= 1'b1;
                                end
                                
                                CA_LIFE: begin
                                    step_counter <= rs2_data[15:0];
                                    if (rs2_data[15:0] != 0) begin
                                        history[history_ptr] <= CAR;
                                        history_ptr <= (history_ptr == 7) ? 0 : history_ptr + 1;
                                        if (history_count < 8)
                                            history_count <= history_count + 1;
                                        state <= LIFE_EVOLVE;
                                    end else begin
                                        ready <= 1'b1;
                                    end
                                end
                                
                                default: ready <= 1'b1;
                            endcase
                        end
                    end
                end
                
                SP_READ_WAIT: begin
                    // Wait one cycle for BRAM address to be registered
                    state <= SP_READ_DONE;
                end
                
                SP_READ_DONE: begin
                    // Now sp_rdata is valid
                    CAR <= sp_rdata;
                    ready <= 1'b1;
                    state <= IDLE;
                end
                
                EVOLVE: begin
                    CAR <= next_car;
                    step_counter <= step_counter - 1;
                    if (step_counter == 1) begin
                        ready <= 1'b1;
                        state <= IDLE;
                    end
                end
                
                LIFE_EVOLVE: begin
                    CAR <= life_next;
                    step_counter <= step_counter - 1;
                    if (step_counter == 1) begin
                        ready <= 1'b1;
                        state <= IDLE;
                    end
                end
                
                MEM_LOAD: begin
                    if (mem_ready) begin
                        mem_assemble[mem_beat*32 +: 32] <= mem_rdata;
                        mem_beat <= mem_beat + 1'b1;
                        mem_addr <= mem_addr + 32'd4;
                        if (mem_beat == 5'd31) begin
                            mem_re <= 1'b0;
                            state <= MEM_LOAD_DONE;
                        end
                    end
                end
                
                MEM_LOAD_DONE: begin
                    CAR <= mem_assemble;
                    rd_data <= 32'h0;
                    ready <= 1'b1;
                    state <= IDLE;
                end
                
                MEM_STORE: begin
                    if (mem_ready) begin
                        if (mem_beat == 5'd31) begin
                            mem_we <= 1'b0;
                            mem_beat <= 5'd0;
                            rd_data <= 32'h0;
                            ready <= 1'b1;
                            state <= IDLE;
                        end else begin
                            mem_beat <= mem_beat + 1'b1;
                            mem_addr <= mem_addr + 32'd4;
                            mem_wdata <= ser_buf[(mem_beat+1)*32 +: 32];
                        end
                    end
                end
                
                DMA_XFER: begin
                    if (dma_counter < dma_length) begin
                        if (dma_direction) begin
                            // Store: scratchpad -> memory, 32 beats per word
                            if (!dma_sp_valid && !dma_req_pending) begin
                                // Register the BRAM address; sp_rdata becomes
                                // valid on the following edge.
                                sp_raddr <= dma_counter[7:0];
                                dma_sp_valid <= 1'b1;
                                state <= DMA_WAIT_READ;
                            end else if (dma_sp_valid && !dma_req_pending) begin
                                // BRAM data is now stable: stage it and emit the
                                // first 32-bit beat.
                                ser_buf <= sp_rdata;
                                mem_addr <= dma_addr + (dma_counter << 7) + (mem_beat << 2);
                                mem_wdata <= sp_rdata[31:0];
                                mem_we <= 1'b1;
                                dma_sp_valid <= 1'b0;
                                dma_req_pending <= 1'b1;
                            end else if (mem_ready) begin
                                if (mem_beat == 5'd31) begin
                                    mem_we <= 1'b0;
                                    dma_counter <= dma_counter + 1'b1;
                                    mem_beat <= 5'd0;
                                    dma_req_pending <= 1'b0;
                                    if (dma_counter + 1'b1 == dma_length) begin
                                        rd_data <= 32'h0;
                                        ready <= 1'b1;
                                        state <= IDLE;
                                    end else begin
                                        state <= DMA_XFER;
                                    end
                                end else begin
                                    mem_beat <= mem_beat + 1'b1;
                                    mem_addr <= mem_addr + 32'd4;
                                    mem_wdata <= ser_buf[(mem_beat+1)*32 +: 32];
                                end
                            end
                        end else begin
                            // Load: memory -> scratchpad, 32 beats per word
                            if (!dma_req_pending) begin
                                mem_addr <= dma_addr + (dma_counter << 7) + (mem_beat << 2);
                                mem_re <= 1'b1;
                                dma_req_pending <= 1'b1;
                            end else if (mem_ready) begin
                                mem_assemble[mem_beat*32 +: 32] <= mem_rdata;
                                mem_re <= 1'b0;
                                dma_req_pending <= 1'b0;
                                if (mem_beat == 5'd31) begin
                                    state <= DMA_LOAD_DONE;
                                end else begin
                                    mem_beat <= mem_beat + 1'b1;
                                end
                            end
                        end
                    end else begin
                        rd_data <= 32'h0;
                        ready <= 1'b1;
                        state <= IDLE;
                    end
                end

                DMA_LOAD_DONE: begin
                    // The full 1024-bit word is assembled; commit it to BRAM.
                    sp_waddr <= dma_counter[7:0];
                    sp_wdata <= mem_assemble;
                    sp_we <= 1'b1;
                    if (dma_counter + 1'b1 == dma_length) begin
                        rd_data <= 32'h0;
                        ready <= 1'b1;
                        dma_counter <= dma_counter + 1'b1;
                        mem_beat <= 5'd0;
                        state <= IDLE;
                    end else begin
                        dma_counter <= dma_counter + 1'b1;
                        mem_beat <= 5'd0;
                        state <= DMA_XFER;
                    end
                end

                DMA_WAIT_READ: begin
                    // At this edge sp_rdata captures scratchpad[sp_raddr].
                    // Return to DMA_XFER to emit the serialised beats.
                    state <= DMA_XFER;
                end

                PATTERN_SEARCH_RUN: begin
                    if (search_shift[31:0] == search_pattern) begin
                        pattern_index <= {22'd0, search_index};
                        rd_data <= {22'd0, search_index};
                        ready <= 1'b1;
                        state <= IDLE;
                    end else if (search_index == 10'd992) begin
                        pattern_index <= 32'hFFFFFFFF;
                        rd_data <= 32'hFFFFFFFF;
                        ready <= 1'b1;
                        state <= IDLE;
                    end else begin
                        search_shift <= search_shift >> 1;
                        search_index <= search_index + 1'b1;
                    end
                end
                
                default: state <= IDLE;
            endcase
        end
    end

endmodule
