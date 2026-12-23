`timescale 1ns/1ps

// Self-checking testbench for the 8x8 variant (ca_coprocessor_8x8).
// Every result is compared against a behavioural reference model written
// independently in this file (1D rule step, 2D life-like step, population
// count, pattern search), not against values copied from the RTL.

module ca_coprocessor_8x8_tb;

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
    wire [31:0] mem_addr;
    wire [63:0] mem_wdata;
    reg  [63:0] mem_rdata;
    wire        mem_we;
    wire        mem_re;
    reg         mem_ready;

    localparam CA_LOAD  = 3'b000;
    localparam CA_STORE = 3'b001;
    localparam CA_GET   = 3'b010;
    localparam CA_SET   = 3'b011;
    localparam CA_STEP  = 3'b100;
    localparam CA_FIND  = 3'b101;
    localparam CA_COUNT = 3'b110;
    localparam CA_LIFE  = 3'b111;

    integer pass_count;
    integer fail_count;

    ca_coprocessor_8x8 dut (
        .clk(clk), .rst_n(rst_n),
        .enable(enable), .funct3(funct3), .funct7(funct7),
        .rs1_data(rs1_data), .rs2_data(rs2_data), .imm(imm),
        .rd_data(rd_data), .ready(ready),
        .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
        .mem_we(mem_we), .mem_re(mem_re), .mem_ready(mem_ready)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    // ------------------------------------------------------------------
    // Behavioural 64-bit memory with randomized 0..3 cycle backpressure.
    // Protocol: mem_re/mem_we are level requests. The DUT drops them on the
    // clock edge after it sees mem_ready, so on the cycle where mem_ready is
    // high the request is still visible. The slave must not treat that
    // trailing cycle as a new request (hence the !mem_ready term below).
    // ------------------------------------------------------------------
    localparam MEM_DEPTH = 4096;
    reg [63:0] mem_model [0:MEM_DEPTH-1];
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
            if (!mem_busy && !mem_ready && (mem_we || mem_re)) begin
                mem_busy  <= 1'b1;
                mem_is_wr <= mem_we;
                mem_wait  <= $urandom_range(3, 0);
            end else if (mem_busy) begin
                if (mem_wait == 3'd0) begin
                    mem_ready <= 1'b1;
                    if (mem_is_wr)
                        mem_model[mem_addr[14:3]] <= mem_wdata;
                    else
                        mem_rdata <= mem_model[mem_addr[14:3]];
                    mem_busy <= 1'b0;
                end else begin
                    mem_wait <= mem_wait - 1'b1;
                end
            end
        end
    end

    // Store-side stability monitor: while a write is outstanding
    // (mem_we high, not yet acknowledged), address and data must not move.
    reg [31:0] mon_addr;
    reg [63:0] mon_wdata;
    reg        mon_track;
    reg        mon_ok;
    initial begin mon_ok = 1'b1; mon_track = 1'b0; end
    always @(posedge clk) begin
        if (!rst_n || !mem_we || mem_ready) begin
            mon_track <= 1'b0;
        end else if (!mon_track) begin
            mon_addr  <= mem_addr;
            mon_wdata <= mem_wdata;
            mon_track <= 1'b1;
        end else if (mem_addr != mon_addr || mem_wdata != mon_wdata) begin
            mon_ok <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // Reference model
    // ------------------------------------------------------------------
    function [63:0] ref_step1d;              // one elementary-CA step, ring of 64
        input [63:0] s;
        input [7:0]  rule;
        integer k;
        reg l, c, r;
        begin
            for (k = 0; k < 64; k = k + 1) begin
                l = s[(k + 63) % 64];
                c = s[k];
                r = s[(k + 1) % 64];
                ref_step1d[k] = rule[{l, c, r}];
            end
        end
    endfunction

    function [63:0] ref_life;                // one life-like step, 8x8 torus
        input [63:0] s;
        input [8:0]  born;
        input [8:0]  survive;
        integer x, y, dx, dy, n;
        begin
            for (y = 0; y < 8; y = y + 1)
                for (x = 0; x < 8; x = x + 1) begin
                    n = 0;
                    for (dy = -1; dy <= 1; dy = dy + 1)
                        for (dx = -1; dx <= 1; dx = dx + 1)
                            if (dx != 0 || dy != 0)
                                n = n + s[((y + dy + 8) % 8) * 8 + ((x + dx + 8) % 8)];
                    ref_life[y*8 + x] = born[n] | (s[y*8 + x] & survive[n]);
                end
        end
    endfunction

    function [31:0] ref_popcount;
        input [63:0] s;
        integer k;
        begin
            ref_popcount = 0;
            for (k = 0; k < 64; k = k + 1)
                ref_popcount = ref_popcount + s[k];
        end
    endfunction

    function [31:0] ref_find;                // first i in 0..32 with s[i+31:i] == p
        input [63:0] s;
        input [31:0] p;
        integer k;
        begin
            ref_find = 32'hFFFFFFFF;
            for (k = 32; k >= 0; k = k - 1)
                if (((s >> k) & 64'hFFFFFFFF) == {32'h0, p})
                    ref_find = k;
        end
    endfunction

    // ------------------------------------------------------------------
    // Instruction helpers
    // ------------------------------------------------------------------
    task exec_instr;
        input [2:0]  f3;
        input [6:0]  f7;
        input [31:0] rs1;
        input [31:0] rs2;
        integer guard;
        begin
            @(posedge clk);
            funct3   <= f3;
            funct7   <= f7;
            rs1_data <= rs1;
            rs2_data <= rs2;
            enable   <= 1'b1;
            @(posedge clk);
            enable <= 1'b0;
            guard = 0;
            while (!ready && guard < 200000) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!ready) begin
                $display("[FAIL] instruction f3=%0d f7=0x%02x never completed", f3, f7);
                fail_count = fail_count + 1;
            end
            @(posedge clk);
        end
    endtask

    task set_car;                            // load all 64 bits through CA_SET
        input [63:0] v;
        begin
            exec_instr(CA_SET, 7'h02, v[31:0], 32'h0);   // init mode clears history
            exec_instr(CA_SET, 7'h00, v[63:32], 32'd1);
        end
    endtask

    reg [63:0] car_rb;
    task get_car;                            // read all 64 bits through CA_GET
        begin
            exec_instr(CA_GET, 7'h00, 32'h0, 32'd0);
            car_rb[31:0] = rd_data;
            exec_instr(CA_GET, 7'h00, 32'h0, 32'd1);
            car_rb[63:32] = rd_data;
        end
    endtask

    task check32;
        input [255:0] name;
        input [31:0]  got;
        input [31:0]  exp;
        begin
            if (got === exp) begin
                pass_count = pass_count + 1;
            end else begin
                $display("[FAIL] %0s: expected 0x%08x, got 0x%08x", name, exp, got);
                fail_count = fail_count + 1;
            end
        end
    endtask

    task check64;
        input [255:0] name;
        input [63:0]  got;
        input [63:0]  exp;
        begin
            if (got === exp) begin
                pass_count = pass_count + 1;
            end else begin
                $display("[FAIL] %0s: expected 0x%016x, got 0x%016x", name, exp, got);
                fail_count = fail_count + 1;
            end
        end
    endtask

    task section;
        input [255:0] name;
        begin
            $display("--- %0s (passed so far: %0d, failed: %0d)", name, pass_count, fail_count);
        end
    endtask

    // ------------------------------------------------------------------
    // Tests
    // ------------------------------------------------------------------
    integer r, g, i, n_before;
    reg [63:0] s, e, saved [0:7];
    reg [8:0]  born, survive;
    reg [31:0] pat;

    initial begin
        pass_count = 0; fail_count = 0;
        rst_n = 0; enable = 0; funct3 = 0; funct7 = 0;
        rs1_data = 0; rs2_data = 0; imm = 0; mem_rdata = 0; mem_ready = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);

        $display("========================================");
        $display("CA Coprocessor 8x8 Testbench");
        $display("========================================");

        // T1: SET/GET of both halves, init mode clears the upper half
        section("T1 SET/GET");
        set_car(64'hCAFEBABE_DEADBEEF);
        get_car;
        check64("SET/GET 64-bit", car_rb, 64'hCAFEBABE_DEADBEEF);
        exec_instr(CA_SET, 7'h02, 32'h12345678, 32'h0);
        get_car;
        check64("init mode clears upper half", car_rb, 64'h00000000_12345678);

        // T2: population count on random states
        section("T2 COUNT");
        for (i = 0; i < 20; i = i + 1) begin
            s = {$urandom, $urandom};
            set_car(s);
            exec_instr(CA_COUNT, 7'h00, 32'h0, 32'h0);
            check32("popcount", rd_data, ref_popcount(s));
        end
        set_car(64'hFFFFFFFF_FFFFFFFF);
        exec_instr(CA_COUNT, 7'h00, 32'h0, 32'h0);
        check32("popcount all ones", rd_data, 32'd64);

        // T3: all 256 elementary rules, 3 steps each, random start
        section("T3 all 256 1D rules");
        for (r = 0; r < 256; r = r + 1) begin
            s = {$urandom, $urandom};
            e = ref_step1d(ref_step1d(ref_step1d(s, r[7:0]), r[7:0]), r[7:0]);
            set_car(s);
            exec_instr(CA_STEP, 7'h00, r, 32'd3);
            get_car;
            check64("1D rule, 3 steps", car_rb, e);
        end

        // T4: CA_STEP with steps=0 leaves the state unchanged
        section("T4 STEP zero steps");
        s = 64'h0123456789ABCDEF;
        set_car(s);
        exec_instr(CA_STEP, 7'h00, 32'd110, 32'd0);
        get_car;
        check64("steps=0 is a no-op", car_rb, s);

        // T5: Conway (reset default) on random states, 1..5 generations
        section("T5 Conway default rule");
        for (i = 0; i < 25; i = i + 1) begin
            s = {$urandom, $urandom};
            e = s;
            for (g = 0; g < (i % 5) + 1; g = g + 1)
                e = ref_life(e, 9'b000001000, 9'b000001100);
            set_car(s);
            exec_instr(CA_LIFE, 7'h00, 32'h0, (i % 5) + 1);
            get_car;
            check64("Conway generations", car_rb, e);
        end
        // Glider returns to the same shape shifted by (1,1) after 4 generations.
        set_car(64'h0000000000070402);
        exec_instr(CA_LIFE, 7'h00, 32'h0, 32'd4);
        get_car;
        check64("glider after 4 generations", car_rb,
                ref_life(ref_life(ref_life(ref_life(64'h0000000000070402,
                9'b000001000, 9'b000001100), 9'b000001000, 9'b000001100),
                9'b000001000, 9'b000001100), 9'b000001000, 9'b000001100));
        check64("glider shifted by one row and column", car_rb, 64'h0000000007040200 << 1);

        // T6: programmable 2D rules (CA_STEP with funct7[3])
        section("T6 programmable 2D rules");
        for (i = 0; i < 20; i = i + 1) begin
            born    = $urandom;
            survive = $urandom;
            exec_instr(CA_STEP, 7'h08, {14'd0, survive, born}, 32'h0);
            check32("set-2D-rule echo", rd_data, {14'd0, survive, born});
            s = {$urandom, $urandom};
            set_car(s);
            exec_instr(CA_LIFE, 7'h00, 32'h0, 32'd2);
            get_car;
            check64("custom 2D rule, 2 generations", car_rb,
                    ref_life(ref_life(s, born, survive), born, survive));
        end
        // HighLife B36/S23
        exec_instr(CA_STEP, 7'h08, {14'd0, 9'b000001100, 9'b001001000}, 32'h0);
        s = {$urandom, $urandom};
        set_car(s);
        exec_instr(CA_LIFE, 7'h00, 32'h0, 32'd3);
        get_car;
        check64("HighLife B36/S23", car_rb,
                ref_life(ref_life(ref_life(s, 9'b001001000, 9'b000001100),
                9'b001001000, 9'b000001100), 9'b001001000, 9'b000001100));
        // restore Conway
        exec_instr(CA_STEP, 7'h08, {14'd0, 9'b000001100, 9'b000001000}, 32'h0);

        // T7: pattern search, found at random positions and not found
        section("T7 FIND");
        for (i = 0; i < 20; i = i + 1) begin
            s = {$urandom, $urandom};
            pat = s >> (i % 33);
            set_car(s);
            exec_instr(CA_FIND, 7'h00, pat, 32'h0);
            check32("find embedded pattern", rd_data, ref_find(s, pat));
        end
        set_car(64'h0);
        exec_instr(CA_FIND, 7'h00, 32'h00000001, 32'h0);
        check32("pattern not found", rd_data, 32'hFFFFFFFF);
        set_car(64'hABCD1234_00000000);
        exec_instr(CA_FIND, 7'h00, 32'hABCD1234, 32'h0);
        check32("pattern at the last position (32)", rd_data, 32'd32);

        // T8: undo history, 8 levels deep, then empty history is a no-op
        section("T8 UNDO");
        s = {$urandom, $urandom};
        set_car(s);
        for (i = 0; i < 8; i = i + 1) begin
            get_car;
            saved[i] = car_rb;
            exec_instr(CA_STEP, 7'h00, 32'd30, 32'd1);
        end
        for (i = 7; i >= 0; i = i - 1) begin
            exec_instr(CA_LIFE, 7'h01, 32'h0, 32'h0);
            get_car;
            check64("undo restores previous state", car_rb, saved[i]);
        end
        exec_instr(CA_LIFE, 7'h01, 32'h0, 32'h0);
        get_car;
        check64("undo with empty history is a no-op", car_rb, saved[0]);

        // T9: scratchpad save/restore across several slots
        section("T9 scratchpad");
        for (i = 0; i < 8; i = i + 1) begin
            saved[i] = {$urandom, $urandom};
            set_car(saved[i]);
            exec_instr(CA_SET, 7'h04, i * 37, 32'h0);        // CAR -> sp[i*37]
        end
        for (i = 7; i >= 0; i = i - 1) begin
            set_car(64'h0);
            exec_instr(CA_GET, 7'h04, i * 37, 32'h0);        // sp[i*37] -> CAR
            get_car;
            check64("scratchpad slot restore", car_rb, saved[i]);
        end

        // T10: CA_STORE / CA_LOAD through the 64-bit memory port
        section("T10 LOAD/STORE");
        s = {$urandom, $urandom};
        set_car(s);
        exec_instr(CA_STORE, 7'h00, 32'h1000, 32'h0);
        check64("store wrote memory", mem_model[32'h1000 >> 3], s);
        mem_model[32'h1008 >> 3] = 64'h0BADCAFE_FEEDF00D;
        exec_instr(CA_LOAD, 7'h00, 32'h1008, 32'h0);
        get_car;
        check64("load read memory", car_rb, 64'h0BADCAFE_FEEDF00D);

        // T11: DMA load memory -> scratchpad, then DMA store back elsewhere
        section("T11 DMA round trip");
        for (i = 0; i < 16; i = i + 1)
            mem_model[(32'h2000 >> 3) + i] = {$urandom, $urandom};
        exec_instr(CA_LOAD, 7'h01, 32'h2000, 32'd16);        // DMA load 16 words
        check32("DMA load status", rd_data, 32'h0);
        for (i = 0; i < 16; i = i + 1) begin
            exec_instr(CA_GET, 7'h04, i, 32'h0);
            get_car;
            check64("DMA-loaded scratchpad word", car_rb, mem_model[(32'h2000 >> 3) + i]);
        end
        exec_instr(CA_STORE, 7'h01, 32'h4000, 32'd16);       // DMA store 16 words
        check32("DMA store status", rd_data, 32'h0);
        for (i = 0; i < 16; i = i + 1)
            check64("DMA-stored memory word", mem_model[(32'h4000 >> 3) + i],
                    mem_model[(32'h2000 >> 3) + i]);
        check32("store bus stable under backpressure", mon_ok, 1);

        // T12: DMA length beyond the scratchpad is rejected
        section("T12 DMA bounds");
        exec_instr(CA_LOAD, 7'h01, 32'h2000, 32'd257);
        check32("DMA load length 257 rejected", rd_data, 32'hFFFFFFFF);
        exec_instr(CA_STORE, 7'h01, 32'h2000, 32'd257);
        check32("DMA store length 257 rejected", rd_data, 32'hFFFFFFFF);

        // T13: reset while a DMA store waits on memory
        section("T13 reset during DMA");
        @(negedge clk);
        funct3 = CA_STORE; funct7 = 7'h01; rs1_data = 32'h6000; rs2_data = 32'd4;
        enable = 1'b1;
        @(negedge clk);
        enable = 1'b0;
        while (!mem_we) @(negedge clk);
        @(negedge clk);
        rst_n = 1'b0;
        #1;
        check32("reset clears DMA control state",
                {mem_we, mem_re, dut.dma_req_pending, dut.dma_sp_valid}, 4'b0000);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        get_car;
        check64("CAR cleared by reset", car_rb, 64'h0);

        $display("========================================");
        $display("Test Summary: %0d/%0d passed", pass_count, pass_count + fail_count);
        if (fail_count == 0)
            $display("ALL TESTS PASSED!");
        else
            $display("FAILURES: %0d", fail_count);
        $display("========================================");
        $finish;
    end

    initial begin
        #50000000;
        $display("ERROR: Testbench timeout!");
        $finish;
    end

endmodule
