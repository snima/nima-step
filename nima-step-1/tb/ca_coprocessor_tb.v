`timescale 1ns/1ps

module ca_coprocessor_tb;

    reg clk;
    reg rst_n;
    reg        enable;
    reg [2:0]  funct3;
    reg [6:0]  funct7;
    reg [31:0] rs1_data;
    reg [31:0] rs2_data;
    reg [11:0] imm;
    wire [31:0] rd_data;
    wire        ready;
    wire [31:0]   mem_addr;
    wire [31:0]   mem_wdata;
    reg  [31:0]   mem_rdata;
    wire          mem_we;
    wire          mem_re;
    reg           mem_ready;
    
    localparam CA_LOAD    = 3'b000;
    localparam CA_STORE   = 3'b001;
    localparam CA_GET     = 3'b010;
    localparam CA_SET     = 3'b011;
    localparam CA_STEP    = 3'b100;
    localparam CA_FIND    = 3'b101;
    localparam CA_COUNT   = 3'b110;
    localparam CA_LIFE    = 3'b111;
    
    integer pass_count;
    integer fail_count;
    integer dma_idx;
    reg [1023:0] expected_dma [0:2];
    
    ca_coprocessor dut (
        .clk(clk),
        .rst_n(rst_n),
        .enable(enable),
        .funct3(funct3),
        .funct7(funct7),
        .rs1_data(rs1_data),
        .rs2_data(rs2_data),
        .imm(imm),
        .rd_data(rd_data),
        .ready(ready),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .mem_rdata(mem_rdata),
        .mem_we(mem_we),
        .mem_re(mem_re),
        .mem_ready(mem_ready)
    );
    
    // ==========================================================
    // Behavioral 32-bit memory model (serialized external bus)
    // The DUT presents a 32-bit data bus; this model reassembles
    // 32 beats into one 1024-bit word and applies randomized
    // backpressure so the serializer handshake is exercised.
    // ==========================================================
    localparam MEM_DEPTH = 65536;
    reg [31:0] mem_model [0:MEM_DEPTH-1];
    reg        mem_busy;
    reg [2:0]  mem_wait;
    reg        mem_is_wr;

    always @(posedge clk) begin
        if (!rst_n) begin
            mem_ready <= 1'b0;
            mem_busy  <= 1'b0;
            mem_wait  <= 3'd0;
        end else begin
            mem_ready <= 1'b0;
            // The DUT drops mem_re/mem_we (or moves to the next beat) on the
            // edge after it sees mem_ready, so the cycle in which mem_ready is
            // high must not be taken as a new request.
            if (!mem_busy && !mem_ready && (mem_we || mem_re)) begin
                mem_busy  <= 1'b1;
                mem_is_wr <= mem_we;
                mem_wait  <= $urandom_range(3, 0);   // 0..3 cycles of backpressure
            end else if (mem_busy) begin
                if (mem_wait == 3'd0) begin
                    mem_ready <= 1'b1;
                    if (mem_is_wr)
                        mem_model[mem_addr[17:2]] <= mem_wdata;
                    else
                        mem_rdata <= mem_model[mem_addr[17:2]];
                    mem_busy <= 1'b0;
                end else begin
                    mem_wait <= mem_wait - 1'b1;
                end
            end
        end
    end

    // Concurrent monitor: for each serialized store beat, mem_addr and
    // mem_wdata must remain stable until mem_ready acknowledges that beat.
    // The DUT keeps mem_we asserted across all 32 beats and presents the next
    // beat's data exactly one cycle after mem_ready. A beat therefore starts
    // either when mem_we first rises (whole transfer) or on the cycle after a
    // mem_ready (beat boundary); on those cycles we re-arm the stability
    // reference. Any change on a non-boundary cycle is a real violation.
    reg [31:0] mon_addr;
    reg [31:0] mon_wdata;
    reg        mon_armed;
    reg        mon_ok;
    reg        mem_we_d;
    reg        mem_ready_d;
    always @(posedge clk) begin
        mem_we_d    <= mem_we;
        mem_ready_d <= mem_ready;
        if (!mem_we) begin
            mon_armed <= 1'b0;
        end else if (mem_we && !mem_we_d) begin
            // First beat of the whole transfer: latch the reference.
            mon_addr  <= mem_addr;
            mon_wdata <= mem_wdata;
            mon_ok    <= 1'b1;
            mon_armed <= 1'b1;
        end else if (mem_we && mem_ready_d) begin
            // Beat boundary: the DUT has presented the next beat's data.
            mon_addr  <= mem_addr;
            mon_wdata <= mem_wdata;
        end else if (mon_armed) begin
            if (mem_addr != mon_addr || mem_wdata != mon_wdata)
                mon_ok <= 1'b0;
        end
    end

    task check_dma_mem;
        input integer word_idx;
        input [1023:0] expected;
        integer w;
        reg [1023:0] got;
        begin
            got = 1024'h0;
            for (w = 0; w < 32; w = w + 1)
                got[w*32 +: 32] = mem_model[(32'h2000 >> 2) + word_idx*32 + w];
            if (got === expected) begin
                $display("[PASS] DMA word %0d memory contents match", word_idx);
                pass_count = pass_count + 1;
            end else begin
                $display("[FAIL] DMA word %0d memory contents mismatch", word_idx);
                fail_count = fail_count + 1;
            end
        end
    endtask

    initial clk = 0;
    always #5 clk = ~clk;
    
    initial begin
        if ($test$plusargs("vcd")) begin
            $dumpfile("ca_coprocessor_tb.vcd");
            $dumpvars(0, ca_coprocessor_tb);
        end
    end
    
    task wait_ready;
        begin
            @(posedge clk);
            enable <= 0;
            while (!ready) @(posedge clk);
            @(posedge clk);
        end
    endtask
    
    task exec_instr;
        input [2:0] f3;
        input [6:0] f7;
        input [31:0] rs1;
        input [31:0] rs2;
        begin
            @(posedge clk);
            funct3 <= f3;
            funct7 <= f7;
            rs1_data <= rs1;
            rs2_data <= rs2;
            enable <= 1;
            wait_ready;
        end
    endtask
    
    task ca_set;
        input [31:0] data;
        input [4:0] chunk;
        begin
            exec_instr(CA_SET, 7'h00, data, {27'b0, chunk});
        end
    endtask
    
    task ca_set_init;
        input [31:0] data;
        begin
            exec_instr(CA_SET, 7'h02, data, 32'h0);
        end
    endtask
    
    task ca_get;
        input [4:0] chunk;
        begin
            exec_instr(CA_GET, 7'h00, 32'h0, {27'b0, chunk});
        end
    endtask
    
    task ca_step;
        input [7:0] rule;
        input [15:0] steps;
        begin
            exec_instr(CA_STEP, 7'h00, {24'b0, rule}, {16'b0, steps});
        end
    endtask
    
    task ca_life;
        input [15:0] generations;
        begin
            exec_instr(CA_LIFE, 7'h00, 32'h0, {16'b0, generations});
        end
    endtask
    
    task ca_undo;
        begin
            exec_instr(CA_LIFE, 7'h01, 32'h0, 32'h0);
        end
    endtask
    
    task ca_count;
        begin
            exec_instr(CA_COUNT, 7'h00, 32'h0, 32'h0);
        end
    endtask
    
    task ca_find;
        input [31:0] pattern;
        begin
            exec_instr(CA_FIND, 7'h00, pattern, 32'h0);
        end
    endtask
    
    task car_to_sp;
        input [7:0] sp_addr;
        begin
            exec_instr(CA_SET, 7'h04, {24'b0, sp_addr}, 32'h0);
        end
    endtask
    
    task sp_to_car;
        input [7:0] sp_addr;
        begin
            exec_instr(CA_GET, 7'h04, {24'b0, sp_addr}, 32'h0);
        end
    endtask
    
    task check;
        input [255:0] name;
        input [31:0] expected;
        begin
            if (rd_data === expected) begin
                $display("[PASS] %0s: got 0x%08x", name, rd_data);
                pass_count = pass_count + 1;
            end else begin
                $display("[FAIL] %0s: expected 0x%08x, got 0x%08x", name, expected, rd_data);
                fail_count = fail_count + 1;
            end
        end
    endtask

    task check_dma_store_word;
        input integer word_idx;
        input [1023:0] expected;
        begin
            $display("[INFO] check_dma_store_word deprecated; use check_dma_mem");
        end
    endtask

    // ==========================================================
    // Reference model (independent of the RTL) and 1024-bit helpers
    // ==========================================================
    function [1023:0] ref_step1d;            // elementary CA, ring of 1024
        input [1023:0] st;
        input [7:0]    rule;
        integer k;
        begin
            for (k = 0; k < 1024; k = k + 1)
                ref_step1d[k] = rule[{st[(k + 1023) % 1024], st[k], st[(k + 1) % 1024]}];
        end
    endfunction

    function [1023:0] ref_life;              // life-like rule, 32x32 torus
        input [1023:0] st;
        input [8:0]    born;
        input [8:0]    survive;
        integer x, y, dx, dy, n;
        begin
            for (y = 0; y < 32; y = y + 1)
                for (x = 0; x < 32; x = x + 1) begin
                    n = 0;
                    for (dy = -1; dy <= 1; dy = dy + 1)
                        for (dx = -1; dx <= 1; dx = dx + 1)
                            if (dx != 0 || dy != 0)
                                n = n + st[((y + dy + 32) % 32) * 32 + ((x + dx + 32) % 32)];
                    ref_life[y*32 + x] = born[n] | (st[y*32 + x] & survive[n]);
                end
        end
    endfunction

    function [31:0] ref_popcount;
        input [1023:0] st;
        integer k;
        begin
            ref_popcount = 0;
            for (k = 0; k < 1024; k = k + 1)
                ref_popcount = ref_popcount + st[k];
        end
    endfunction

    function [31:0] ref_find;                // first i in 0..992 with st[i+31:i] == p
        input [1023:0] st;
        input [31:0]   p;
        integer k;
        begin
            ref_find = 32'hFFFFFFFF;
            for (k = 992; k >= 0; k = k - 1)
                if (st[k +: 32] == p)
                    ref_find = k;
        end
    endfunction

    function [1023:0] rand1024;
        input dummy;
        integer k;
        begin
            for (k = 0; k < 32; k = k + 1)
                rand1024[k*32 +: 32] = $urandom;
        end
    endfunction

    reg [1023:0] car_rb;
    task set_car;                            // whole CAR through CA_SET (clears history)
        input [1023:0] v;
        integer k;
        begin
            ca_set_init(v[31:0]);
            for (k = 1; k < 32; k = k + 1)
                ca_set(v[k*32 +: 32], k[4:0]);
        end
    endtask

    task get_car;
        integer k;
        begin
            for (k = 0; k < 32; k = k + 1) begin
                ca_get(k[4:0]);
                car_rb[k*32 +: 32] = rd_data;
            end
        end
    endtask

    task check1024;
        input [255:0]  name;
        input [1023:0] got;
        input [1023:0] exp;
        begin
            if (got === exp) begin
                pass_count = pass_count + 1;
            end else begin
                $display("[FAIL] %0s: 1024-bit mismatch (first differing bit %0d)", name, first_diff(got, exp));
                fail_count = fail_count + 1;
            end
        end
    endtask

    function integer first_diff;
        input [1023:0] a;
        input [1023:0] b;
        integer k;
        begin
            first_diff = -1;
            for (k = 1023; k >= 0; k = k - 1)
                if (a[k] !== b[k]) first_diff = k;
        end
    endfunction

    task check_q;                            // quiet 32-bit check (only failures print)
        input [255:0] name;
        input [31:0]  got;
        input [31:0]  exp;
        begin
            if (got === exp) pass_count = pass_count + 1;
            else begin
                $display("[FAIL] %0s: expected 0x%08x, got 0x%08x", name, exp, got);
                fail_count = fail_count + 1;
            end
        end
    endtask

    integer ti, tg, tr;
    reg [1023:0] ts, te;
    reg [1023:0] tsaved [0:7];
    reg [8:0] tborn, tsurv;
    reg [31:0] tpat;

    initial begin
        pass_count = 0;
        fail_count = 0;
        rst_n = 0;
        enable = 0;
        funct3 = 0;
        funct7 = 0;
        rs1_data = 0;
        rs2_data = 0;
        imm = 0;
        mem_rdata = 0;
        mem_ready = 0;
        
        repeat(5) @(posedge clk);
        rst_n = 1;
        repeat(3) @(posedge clk);
        
        $display("========================================");
        $display("CA Coprocessor 32x32 Testbench");
        $display("(BRAM-compatible with 2-cycle read)");
        $display("========================================");
        
        // ==========================================
        // Test 1: Multi-chunk SET/GET
        // ==========================================
        $display("\n--- Test 1: Multi-chunk SET/GET ---");
        
        ca_set_init(32'h0);
        ca_set(32'hDEADBEEF, 5'd0);
        ca_set(32'hCAFEBABE, 5'd1);
        ca_set(32'h12345678, 5'd15);
        ca_set(32'hAAAA5555, 5'd31);
        
        ca_get(5'd0);
        check("Chunk 0", 32'hDEADBEEF);
        
        ca_get(5'd1);
        check("Chunk 1", 32'hCAFEBABE);
        
        ca_get(5'd15);
        check("Chunk 15", 32'h12345678);
        
        ca_get(5'd31);
        check("Chunk 31", 32'hAAAA5555);
        
        ca_get(5'd2);
        check("Chunk 2 (unset)", 32'h0);
        
        ca_get(5'd16);
        check("Chunk 16 (unset)", 32'h0);
        
        // ==========================================
        // Test 2: CA_SET_INIT (clear mode)
        // ==========================================
        $display("\n--- Test 2: CA_SET_INIT (clear mode) ---");
        
        ca_set(32'h11111111, 5'd5);
        ca_set(32'h22222222, 5'd10);
        ca_set_init(32'h12340000);
        
        ca_get(5'd0);
        check("Chunk 0 after init", 32'h12340000);
        
        ca_get(5'd5);
        check("Chunk 5 cleared", 32'h0);
        
        ca_get(5'd10);
        check("Chunk 10 cleared", 32'h0);
        
        // ==========================================
        // Test 3: CA_COUNT
        // ==========================================
        $display("\n--- Test 3: CA_COUNT ---");
        
        ca_set_init(32'hFFFFFFFF);
        ca_set(32'h0000FFFF, 5'd1);
        ca_set(32'h000000FF, 5'd2);
        
        ca_count;
        check("Population (32+16+8=56)", 32'd56);
        
        // ==========================================
        // Test 4: CA_STEP Rule 30
        // ==========================================
        $display("\n--- Test 4: CA_STEP Rule 30 ---");
        
        // Bit 17 set -> after Rule 30 -> bits 16,17,18 set = 0x00070000
        ca_set_init(32'h00020000);
        ca_step(8'd30, 16'd1);
        
        ca_get(5'd0);
        check("Rule 30 step", 32'h00070000);  // FIXED: was 0x00038000
        
        // ==========================================
        // Test 5: CA_LIFE Blinker
        // ==========================================
        $display("\n--- Test 5: CA_LIFE Blinker ---");
        
        ca_set_init(32'h0);
        ca_set(32'h00070000, 5'd1);
        
        ca_count;
        check("Blinker initial population", 32'd3);
        
        ca_get(5'd0);
        $display("  Before LIFE:");
        $display("    chunk0=0x%08x", rd_data);
        ca_get(5'd1);
        $display("    chunk1=0x%08x", rd_data);
        ca_get(5'd2);
        $display("    chunk2=0x%08x", rd_data);
        
        ca_life(16'd1);
        
        ca_get(5'd0);
        $display("  After 1 gen:");
        $display("    chunk0=0x%08x", rd_data);
        check("Vertical blinker chunk0", 32'h00020000);
        
        ca_get(5'd1);
        $display("    chunk1=0x%08x", rd_data);
        check("Vertical blinker chunk1", 32'h00020000);
        
        ca_get(5'd2);
        $display("    chunk2=0x%08x", rd_data);
        check("Vertical blinker chunk2", 32'h00020000);
        
        ca_count;
        check("Blinker population after 1 gen", 32'd3);
        
        ca_life(16'd1);
        
        ca_get(5'd1);
        check("Blinker back to horizontal", 32'h00070000);
        
        ca_get(5'd0);
        check("Chunk0 empty after 2 gens", 32'h0);
        
        ca_get(5'd2);
        check("Chunk2 empty after 2 gens", 32'h0);
        
        // ==========================================
        // Test 6: CA_LIFE Glider
        // ==========================================
        $display("\n--- Test 6: CA_LIFE Glider ---");
        
        ca_set_init(32'h0);
        ca_set(32'h00000002, 5'd0);
        ca_set(32'h00000004, 5'd1);
        ca_set(32'h00000007, 5'd2);
        
        ca_count;
        check("Glider initial population", 32'd5);
        
        ca_life(16'd4);
        
        ca_count;
        check("Glider population after 4 gens", 32'd5);
        
        // ==========================================
        // Test 7: CA_FIND
        // ==========================================
        $display("\n--- Test 7: CA_FIND ---");
        
        ca_set_init(32'h0);
        ca_set(32'hABCD1234, 5'd5);
        
        ca_find(32'hABCD1234);
        check("Find pattern at bit 160", 32'd160);
        
        ca_find(32'h99999999);
        check("Pattern not found", 32'hFFFFFFFF);
        
        // ==========================================
        // Test 8: Full 32x32 grid operations
        // ==========================================
        $display("\n--- Test 8: Full 32x32 grid ---");
        
        ca_set_init(32'h55555555);
        ca_set(32'hAAAAAAAA, 5'd1);
        ca_set(32'h55555555, 5'd2);
        ca_set(32'hAAAAAAAA, 5'd3);
        ca_set(32'h55555555, 5'd4);
        ca_set(32'hAAAAAAAA, 5'd5);
        ca_set(32'h55555555, 5'd6);
        ca_set(32'hAAAAAAAA, 5'd7);
        ca_set(32'h55555555, 5'd8);
        ca_set(32'hAAAAAAAA, 5'd9);
        ca_set(32'h55555555, 5'd10);
        ca_set(32'hAAAAAAAA, 5'd11);
        ca_set(32'h55555555, 5'd12);
        ca_set(32'hAAAAAAAA, 5'd13);
        ca_set(32'h55555555, 5'd14);
        ca_set(32'hAAAAAAAA, 5'd15);
        ca_set(32'h55555555, 5'd16);
        ca_set(32'hAAAAAAAA, 5'd17);
        ca_set(32'h55555555, 5'd18);
        ca_set(32'hAAAAAAAA, 5'd19);
        ca_set(32'h55555555, 5'd20);
        ca_set(32'hAAAAAAAA, 5'd21);
        ca_set(32'h55555555, 5'd22);
        ca_set(32'hAAAAAAAA, 5'd23);
        ca_set(32'h55555555, 5'd24);
        ca_set(32'hAAAAAAAA, 5'd25);
        ca_set(32'h55555555, 5'd26);
        ca_set(32'hAAAAAAAA, 5'd27);
        ca_set(32'h55555555, 5'd28);
        ca_set(32'hAAAAAAAA, 5'd29);
        ca_set(32'h55555555, 5'd30);
        ca_set(32'hAAAAAAAA, 5'd31);
        
        ca_count;
        check("Checkerboard population (512)", 32'd512);
        
        ca_get(5'd0);
        check("Checkerboard row 0", 32'h55555555);
        
        ca_get(5'd1);
        check("Checkerboard row 1", 32'hAAAAAAAA);
        
        ca_get(5'd30);
        check("Checkerboard row 30", 32'h55555555);
        
        ca_get(5'd31);
        check("Checkerboard row 31", 32'hAAAAAAAA);
        
        // ==========================================
        // Test 9: CA_UNDO
        // ==========================================
        $display("\n--- Test 9: CA_UNDO ---");
        
        ca_set_init(32'h00000001);
        ca_life(16'd1);
        
        ca_get(5'd0);
        $display("  After 1 gen: chunk0=0x%08x", rd_data);
        
        ca_undo;
        
        ca_get(5'd0);
        check("After UNDO", 32'h00000001);
        
        // ==========================================
        // Test 10: Scratchpad ops (BRAM version)
        // ==========================================
        $display("\n--- Test 10: Scratchpad ops (BRAM) ---");
        
        ca_set_init(32'hFEEDFACE);
        ca_set(32'hDEADC0DE, 5'd1);
        ca_set(32'h12345678, 5'd2);
        
        ca_get(5'd0);
        $display("  Initial CAR chunk0=0x%08x", rd_data);
        ca_get(5'd1);
        $display("  Initial CAR chunk1=0x%08x", rd_data);
        
        car_to_sp(8'd0);
        $display("  Saved CAR to scratchpad[0]");
        
        car_to_sp(8'd5);
        $display("  Saved CAR to scratchpad[5]");
        
        ca_set_init(32'h0);
        ca_set(32'hAAAABBBB, 5'd1);
        
        ca_get(5'd0);
        check("CAR cleared chunk0", 32'h0);
        
        ca_get(5'd1);
        check("CAR modified chunk1", 32'hAAAABBBB);
        
        $display("  Restoring from scratchpad[0]...");
        sp_to_car(8'd0);
        
        ca_get(5'd0);
        check("Restored chunk0", 32'hFEEDFACE);
        
        ca_get(5'd1);
        check("Restored chunk1", 32'hDEADC0DE);
        
        ca_get(5'd2);
        check("Restored chunk2", 32'h12345678);
        
        ca_set_init(32'h0);
        sp_to_car(8'd5);
        
        ca_get(5'd0);
        check("Restored from slot5 chunk0", 32'hFEEDFACE);
        
        // ==========================================
        // Test 11: Multiple scratchpad slots
        // ==========================================
        $display("\n--- Test 11: Multiple scratchpad slots ---");
        
        ca_set_init(32'h11111111);
        car_to_sp(8'd10);
        
        ca_set_init(32'h22222222);
        car_to_sp(8'd20);
        
        ca_set_init(32'h33333333);
        car_to_sp(8'd30);
        
        sp_to_car(8'd10);
        ca_get(5'd0);
        check("Slot 10 restore", 32'h11111111);
        
        sp_to_car(8'd20);
        ca_get(5'd0);
        check("Slot 20 restore", 32'h22222222);
        
        sp_to_car(8'd30);
        ca_get(5'd0);
        check("Slot 30 restore", 32'h33333333);
        
        sp_to_car(8'd10);
        ca_get(5'd0);
        check("Back to slot 10", 32'h11111111);
        
        // ==========================================
        // Test 12: Memory load/store
        // ==========================================
        $display("\n--- Test 12: Memory load/store ---");
        
        ca_set_init(32'h0D3A7E57);
        
        // CA_STORE now serializes CAR as 32 beats of 32 bits over the model bus.
        exec_instr(CA_STORE, 7'h00, 32'h1000, 32'h0);
        check("Memory store complete", 32'h0);
        
        ca_set_init(32'h0);
        
        // Preload the model with the word we expect to read back, then CA_LOAD
        // assembles it from 32 serialized beats.
        mem_model[32'h1000 >> 2] = 32'h0BADCAFE;
        exec_instr(CA_LOAD, 7'h00, 32'h1000, 32'h0);
        
        ca_get(5'd0);
        check("Memory load data", 32'h0BADCAFE);

        // ==========================================
        // Test 13: Sequential DMA store from BRAM
        // ==========================================
        $display("\n--- Test 13: Sequential DMA store ---");

        expected_dma[0] = 1024'h0;
        expected_dma[0][31:0] = 32'h11111111;
        ca_set_init(32'h11111111);
        car_to_sp(8'd0);

        expected_dma[1] = 1024'h0;
        expected_dma[1][31:0] = 32'h22222222;
        expected_dma[1][1023:992] = 32'hAAAAAAAA;
        ca_set_init(32'h22222222);
        ca_set(32'hAAAAAAAA, 5'd31);
        car_to_sp(8'd1);

        expected_dma[2] = 1024'h0;
        expected_dma[2][31:0] = 32'h33333333;
        expected_dma[2][191:160] = 32'hBBBBBBBB;
        ca_set_init(32'h33333333);
        ca_set(32'hBBBBBBBB, 5'd5);
        car_to_sp(8'd2);

        @(negedge clk);
        funct3 = CA_STORE;
        funct7 = 7'h01;
        rs1_data = 32'h2000;
        rs2_data = 32'd3;
        enable = 1'b1;
        @(negedge clk);
        enable = 1'b0;

        // The DMA store streams three 1024-bit scratchpad words to memory as
        // 32 beats each. Wait for the instruction to complete, then verify the
        // serialized contents land at the correct byte offsets in the model.
        while (!ready) @(negedge clk);
        @(posedge clk);

        for (dma_idx = 0; dma_idx < 3; dma_idx = dma_idx + 1)
            check_dma_mem(dma_idx, expected_dma[dma_idx]);

        if (mon_ok) begin
            $display("[PASS] Serial store bus held stable under backpressure");
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] Serial store bus changed during backpressure");
            fail_count = fail_count + 1;
        end

        // ==========================================
        // Test 14: Reset during a stalled DMA request
        // ==========================================
        $display("\n--- Test 14: Reset during DMA backpressure ---");

        @(negedge clk);
        funct3 = CA_STORE;
        funct7 = 7'h01;
        rs1_data = 32'h3000;
        rs2_data = 32'd1;
        enable = 1'b1;
        @(negedge clk);
        enable = 1'b0;

        while (!mem_we) @(negedge clk);
        repeat (2) @(negedge clk);
        rst_n = 1'b0;
        #1;

        if (!mem_we && !mem_re && !dut.dma_req_pending && !dut.dma_sp_valid) begin
            $display("[PASS] Reset cleared DMA request and scratchpad-valid state");
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] Reset left DMA control state asserted");
            fail_count = fail_count + 1;
        end

        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        
        // ==========================================
        // Test 15: all 256 elementary rules vs reference (random 1024-bit state)
        // ==========================================
        $display("\n--- Test 15: All 256 1D rules vs reference ---");
        for (tr = 0; tr < 256; tr = tr + 1) begin
            ts = rand1024(0);
            te = ref_step1d(ref_step1d(ts, tr[7:0]), tr[7:0]);
            set_car(ts);
            ca_step(tr[7:0], 16'd2);
            get_car;
            check1024("1D rule, 2 steps", car_rb, te);
        end
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Test 16: Conway and programmable 2D rules vs reference
        // ==========================================
        $display("\n--- Test 16: 2D rules vs reference ---");
        for (ti = 0; ti < 8; ti = ti + 1) begin
            ts = rand1024(0);
            te = ts;
            for (tg = 0; tg < (ti % 4) + 1; tg = tg + 1)
                te = ref_life(te, 9'b000001000, 9'b000001100);
            set_car(ts);
            ca_life((ti % 4) + 1);
            get_car;
            check1024("Conway, random state", car_rb, te);
        end
        for (ti = 0; ti < 8; ti = ti + 1) begin
            tborn = $urandom;
            tsurv = $urandom;
            exec_instr(CA_STEP, 7'h08, {14'd0, tsurv, tborn}, 32'h0);
            check_q("set-2D-rule echo", rd_data, {14'd0, tsurv, tborn});
            ts = rand1024(0);
            set_car(ts);
            ca_life(16'd2);
            get_car;
            check1024("custom 2D rule, 2 generations", car_rb,
                      ref_life(ref_life(ts, tborn, tsurv), tborn, tsurv));
        end
        exec_instr(CA_STEP, 7'h08, {14'd0, 9'b000001100, 9'b000001000}, 32'h0);  // back to Conway
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Test 17: COUNT and FIND vs reference, including the last position
        // ==========================================
        $display("\n--- Test 17: COUNT/FIND vs reference ---");
        for (ti = 0; ti < 10; ti = ti + 1) begin
            ts = rand1024(0);
            tpat = ts >> ((ti * 97) % 993);
            set_car(ts);
            ca_count;
            check_q("popcount", rd_data, ref_popcount(ts));
            ca_find(tpat);
            check_q("find embedded pattern", rd_data, ref_find(ts, tpat));
        end
        ts = 1024'h0;
        ts[1023:992] = 32'hC0FFEE11;
        set_car(ts);
        ca_find(32'hC0FFEE11);
        check_q("find at last position (992)", rd_data, 32'd992);
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Test 18: UNDO 8 levels deep, then empty history; STEP with 0 steps
        // ==========================================
        $display("\n--- Test 18: UNDO depth and zero-step STEP ---");
        ts = rand1024(0);
        set_car(ts);
        for (ti = 0; ti < 8; ti = ti + 1) begin
            get_car;
            tsaved[ti] = car_rb;
            ca_step(8'd110, 16'd1);
        end
        for (ti = 7; ti >= 0; ti = ti - 1) begin
            ca_undo;
            get_car;
            check1024("undo restores previous state", car_rb, tsaved[ti]);
        end
        ca_undo;
        get_car;
        check1024("undo with empty history is a no-op", car_rb, tsaved[0]);
        ca_step(8'd30, 16'd0);
        get_car;
        check1024("steps=0 is a no-op", car_rb, tsaved[0]);
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Test 19: full 32-beat CA_LOAD / CA_STORE round trip
        // ==========================================
        $display("\n--- Test 19: Full serialized LOAD/STORE ---");
        ts = rand1024(0);
        for (ti = 0; ti < 32; ti = ti + 1)
            mem_model[(32'h5000 >> 2) + ti] = ts[ti*32 +: 32];
        ca_set_init(32'h0);
        exec_instr(CA_LOAD, 7'h00, 32'h5000, 32'h0);
        get_car;
        check1024("all 32 beats loaded", car_rb, ts);
        exec_instr(CA_STORE, 7'h00, 32'h6000, 32'h0);
        te = 1024'h0;
        for (ti = 0; ti < 32; ti = ti + 1)
            te[ti*32 +: 32] = mem_model[(32'h6000 >> 2) + ti];
        check1024("all 32 beats stored", te, ts);
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Test 20: DMA load memory -> scratchpad, DMA store back, bounds check
        // ==========================================
        $display("\n--- Test 20: DMA load round trip and bounds ---");
        for (ti = 0; ti < 4; ti = ti + 1) begin
            tsaved[ti] = rand1024(0);
            for (tg = 0; tg < 32; tg = tg + 1)
                mem_model[(32'h7000 >> 2) + ti*32 + tg] = tsaved[ti][tg*32 +: 32];
        end
        exec_instr(CA_LOAD, 7'h01, 32'h7000, 32'd4);
        check_q("DMA load status", rd_data, 32'h0);
        for (ti = 0; ti < 4; ti = ti + 1) begin
            sp_to_car(ti[7:0]);
            get_car;
            check1024("DMA-loaded scratchpad word", car_rb, tsaved[ti]);
        end
        exec_instr(CA_STORE, 7'h01, 32'h8000, 32'd4);
        for (ti = 0; ti < 4; ti = ti + 1) begin
            te = 1024'h0;
            for (tg = 0; tg < 32; tg = tg + 1)
                te[tg*32 +: 32] = mem_model[(32'h8000 >> 2) + ti*32 + tg];
            check1024("DMA-stored memory word", te, tsaved[ti]);
        end
        exec_instr(CA_LOAD, 7'h01, 32'h7000, 32'd257);
        check_q("DMA length 257 rejected", rd_data, 32'hFFFFFFFF);
        $display("  done (%0d passed, %0d failed so far)", pass_count, fail_count);

        // ==========================================
        // Summary
        // ==========================================
        $display("\n========================================");
        $display("Test Summary: %0d/%0d passed", pass_count, pass_count + fail_count);
        if (fail_count == 0)
            $display("ALL TESTS PASSED!");
        else
            $display("FAILURES: %0d", fail_count);
        $display("========================================");
        
        $finish;
    end
    
    initial begin
        #200000000;
        $display("ERROR: Testbench timeout!");
        $finish;
    end

endmodule
