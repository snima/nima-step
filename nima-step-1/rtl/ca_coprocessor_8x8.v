`timescale 1ns/1ps

module ca_coprocessor_8x8 (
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
    
    // Memory interface (64 bits for 8x8 grid)
    output reg [31:0]  mem_addr,
    output reg [63:0]  mem_wdata,
    input wire [63:0]  mem_rdata,
    output reg         mem_we,
    output reg         mem_re,
    input wire         mem_ready
);

    // ========== Configuration ==========
    localparam SCRATCHPAD_SIZE = 256;
    localparam HISTORY_DEPTH = 8;
    localparam CA_WIDTH = 64;
    localparam GRID_DIM = 8;
    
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
    // Inputs kept for interface compatibility but not decoded.
    wire unused_inputs = &{1'b0, imm, rs2_data[31:16], funct7[6:4]};
    wire set_init_mode = funct7[1];
    wire is_sp_to_car = (funct3 == CA_GET) && funct7[2];
    wire is_car_to_sp = (funct3 == CA_SET) && funct7[2];
    wire is_set_2d_rule = (funct3 == CA_STEP) && funct7[3];
    
    // ========== Registers ==========
    reg [63:0] CAR;
    
    // ========== Block RAM Scratchpad ==========
    (* ram_style = "block" *)
    reg [63:0] scratchpad [0:SCRATCHPAD_SIZE-1];
    
    reg [7:0]  sp_raddr;
    reg [63:0] sp_rdata;
    reg [7:0]  sp_waddr;
    reg [63:0] sp_wdata;
    reg        sp_we;
    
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
    reg [63:0] history [0:HISTORY_DEPTH-1];
    reg [2:0]  history_ptr;
    reg [3:0]  history_count;
    reg [7:0]  rule_reg;
    reg [8:0]  birth_rule;
    reg [8:0]  survival_rule;
    reg [15:0] step_counter;
    
    // DMA state
    reg [31:0] dma_addr;
    reg [15:0] dma_length;
    reg [15:0] dma_counter;
    reg        dma_direction;
    reg        dma_req_pending;
    reg        dma_sp_valid;
    
    // ========== State Machine ==========
    reg [3:0] state;
    localparam IDLE         = 4'd0;
    localparam EVOLVE       = 4'd1;
    localparam MEM_OP       = 4'd2;
    localparam LIFE_EVOLVE  = 4'd3;
    localparam DMA_XFER     = 4'd4;
    localparam SP_READ_WAIT = 4'd5;
    localparam SP_READ_DONE = 4'd6;
    localparam DMA_WAIT_READ = 4'd7;
    localparam PATTERN_SEARCH_RUN = 4'd8;
    
    // ========== 1D CA Evolution ==========
    wire [63:0] next_car;
    genvar i;
    generate
        for (i = 0; i < 64; i = i + 1) begin : ca_cells
            wire left   = CAR[(i == 0) ? 63 : i-1];
            wire center = CAR[i];
            wire right  = CAR[(i == 63) ? 0 : i+1];
            wire [2:0] neighborhood = {left, center, right};
            assign next_car[i] = rule_reg[neighborhood];
        end
    endgenerate
    
    // ========== 2D Game of Life (8x8) ==========
    wire [63:0] life_next;
    genvar life_i;
    generate
        for (life_i = 0; life_i < 64; life_i = life_i + 1) begin : life_cells
            wire [2:0] x = life_i[2:0];      // 8 columns (0-7)
            wire [2:0] y = life_i[5:3];      // 8 rows (0-7)
            
            wire [2:0] x_left  = (x == 0) ? 7 : x - 1;
            wire [2:0] x_right = (x == 7) ? 0 : x + 1;
            wire [2:0] y_up    = (y == 0) ? 7 : y - 1;
            wire [2:0] y_down  = (y == 7) ? 0 : y + 1;
            
            wire n_nw = CAR[{y_up,   x_left}];
            wire n_n  = CAR[{y_up,   x}];
            wire n_ne = CAR[{y_up,   x_right}];
            wire n_w  = CAR[{y,      x_left}];
            wire n_e  = CAR[{y,      x_right}];
            wire n_sw = CAR[{y_down, x_left}];
            wire n_s  = CAR[{y_down, x}];
            wire n_se = CAR[{y_down, x_right}];
            
            wire [3:0] neighbor_count = {3'd0, n_nw} + {3'd0, n_n} + {3'd0, n_ne} + {3'd0, n_w}
                                       + {3'd0, n_e} + {3'd0, n_sw} + {3'd0, n_s} + {3'd0, n_se};
            
            wire life_born = birth_rule[neighbor_count];
            wire life_survive = survival_rule[neighbor_count];
            assign life_next[life_i] = life_born | (CAR[life_i] & life_survive);
        end
    endgenerate
    
    // ========== Sequential Pattern Search ==========
    reg [31:0] search_pattern;
    reg [5:0] search_index;
    reg [63:0] search_shift;
    
    // ========== Population Count (64 bits) ==========
    function [6:0] popcount;  // 0-64 needs 7 bits
        input [63:0] data;
        integer k;
        begin
            popcount = 0;
            for (k = 0; k < 64; k = k + 1)
                popcount = popcount + {6'd0, data[k]};
        end
    endfunction
    
    // ========== Chunk Read Multiplexer (2 chunks for 8x8) ==========
    reg [31:0] chunk_read;
    always @(*) begin
        case (rs2_data[0])
            1'd0: chunk_read = CAR[31:0];    // Lower half
            1'd1: chunk_read = CAR[63:32];   // Upper half
        endcase
    end
    
    // ========== Main FSM ==========
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            CAR <= 64'h0;
            state <= IDLE;
            ready <= 1'b0;
            step_counter <= 16'd0;
            mem_we <= 1'b0;
            mem_re <= 1'b0;
            rd_data <= 32'h0;
            rule_reg <= 8'h0;
            birth_rule <= 9'b000001000;      // Conway's B3
            survival_rule <= 9'b000001100;   // Conway's S23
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
            sp_wdata <= 64'h0;
            sp_we <= 1'b0;
            search_pattern <= 32'h0;
            search_index <= 6'd0;
            search_shift <= 64'h0;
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
                            birth_rule <= rs1_data[8:0];
                            survival_rule <= rs1_data[17:9];
                            rd_data <= {14'd0, rs1_data[17:0]};
                            ready <= 1'b1;
                        end else if (is_sp_to_car) begin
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
                                state <= DMA_XFER;
                            end
                        end else begin
                            case (funct3)
                                CA_LOAD: begin
                                    mem_addr <= rs1_data;
                                    mem_re <= 1'b1;
                                    state <= MEM_OP;
                                end
                                
                                CA_STORE: begin
                                    mem_addr <= rs1_data;
                                    mem_wdata <= CAR;
                                    mem_we <= 1'b1;
                                    state <= MEM_OP;
                                end
                                
                                CA_GET: begin
                                    rd_data <= chunk_read;
                                    ready <= 1'b1;
                                end
                                
                                CA_SET: begin
                                    if (set_init_mode) begin
                                        CAR <= {32'h0, rs1_data};
                                        history_ptr <= 3'd0;
                                        history_count <= 4'd0;
                                    end else begin
                                        case (rs2_data[0])
                                            1'd0: CAR[31:0]  <= rs1_data;
                                            1'd1: CAR[63:32] <= rs1_data;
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
                                    search_index <= 6'd0;
                                    search_shift <= CAR;
                                    state <= PATTERN_SEARCH_RUN;
                                end
                                
                                CA_COUNT: begin
                                    rd_data <= {25'd0, popcount(CAR)};  // 7 bits for count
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
                    state <= SP_READ_DONE;
                end
                
                SP_READ_DONE: begin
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
                
                MEM_OP: begin
                    if (mem_ready) begin
                        if (mem_re) begin
                            CAR <= mem_rdata;
                            mem_re <= 1'b0;
                            rd_data <= 32'h0;
                        end else if (mem_we) begin
                            mem_we <= 1'b0;
                            rd_data <= 32'h0;
                        end
                        ready <= 1'b1;
                        state <= IDLE;
                    end
                end
                
                DMA_XFER: begin
                    if (dma_counter < dma_length) begin
                        if (dma_direction) begin
                            // Store: scratchpad -> memory
                            if (!dma_sp_valid && !dma_req_pending) begin
                                // Register the BRAM address. sp_rdata is updated
                                // on the following edge, so wait before using it.
                                sp_raddr <= dma_counter[7:0];
                                dma_sp_valid <= 1'b1;
                                state <= DMA_WAIT_READ;
                            end else if (dma_sp_valid && !dma_req_pending) begin
                                // BRAM data is stable from the completed read.
                                mem_addr <= dma_addr + ({16'd0, dma_counter} << 3);  // 64 bits = 8 bytes
                                mem_wdata <= sp_rdata;
                                mem_we <= 1'b1;
                                dma_req_pending <= 1'b1;
                            end else if (mem_ready) begin
                                mem_we <= 1'b0;
                                dma_counter <= dma_counter + 1;
                                dma_req_pending <= 1'b0;
                                dma_sp_valid <= 1'b0;
                            end
                        end else begin
                            // Load: memory -> scratchpad
                            if (!dma_req_pending) begin
                                mem_addr <= dma_addr + ({16'd0, dma_counter} << 3);  // 64 bits = 8 bytes
                                mem_re <= 1'b1;
                                dma_req_pending <= 1'b1;
                            end else if (mem_ready) begin
                                sp_waddr <= dma_counter[7:0];
                                sp_wdata <= mem_rdata;
                                sp_we <= 1'b1;
                                mem_re <= 1'b0;
                                dma_counter <= dma_counter + 1;
                                dma_req_pending <= 1'b0;
                            end
                        end
                    end else begin
                        rd_data <= 32'h0;
                        ready <= 1'b1;
                        state <= IDLE;
                    end
                end

                DMA_WAIT_READ: begin
                    // At this edge sp_rdata captures scratchpad[sp_raddr].
                    // Consume it after returning to DMA_XFER on the next edge.
                    state <= DMA_XFER;
                end

                PATTERN_SEARCH_RUN: begin
                    if (search_shift[31:0] == search_pattern) begin
                        rd_data <= {26'd0, search_index};
                        ready <= 1'b1;
                        state <= IDLE;
                    end else if (search_index == 6'd32) begin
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
