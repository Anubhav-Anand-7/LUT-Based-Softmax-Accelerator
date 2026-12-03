`timescale 1ns / 1ps
// Self-checking testbench for softmax_accelerator (N=4, DATA_W=16)
module tb_softmax_accelerator;

    parameter N      = 4;
    parameter DATA_W = 16;
    localparam CLK_P = 10;
    localparam LAT   = 4*N + 2;      // edges from start-sampling edge (counted as 1) until done is visible

    reg                    clk = 0, rst_n = 0, start = 0;
    reg  [N*DATA_W-1:0]    data_in_flat = 0;
    wire [N*DATA_W-1:0]    data_out_flat;
    wire                   done, busy;

    softmax_accelerator #(.N(N), .DATA_W(DATA_W)) dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .data_in_flat(data_in_flat), .data_out_flat(data_out_flat),
        .done(done), .busy(busy));

    always #(CLK_P/2) clk = ~clk;

    // ------------------------------------------------------------------
    // Waveform helpers: flat aliases of DUT internals (arrays are not
    // reliably dumped by every viewer) and a test-name marker.
    // ------------------------------------------------------------------
    wire [2:0]        w_state   = dut.state;
    wire [3:0]        w_counter = dut.counter;
    wire [DATA_W-1:0] w_max_val = dut.max_val;
    wire [31:0]       w_sum_exp = dut.sum_exp;
    wire [DATA_W-1:0] w_din0 = dut.data_in[0], w_din1 = dut.data_in[1],
                      w_din2 = dut.data_in[2], w_din3 = dut.data_in[3];
    wire [DATA_W-1:0] w_exp0 = dut.exp_buf[0], w_exp1 = dut.exp_buf[1],
                      w_exp2 = dut.exp_buf[2], w_exp3 = dut.exp_buf[3];
    wire [DATA_W-1:0] w_out0 = data_out_flat[0*DATA_W +: DATA_W],
                      w_out1 = data_out_flat[1*DATA_W +: DATA_W],
                      w_out2 = data_out_flat[2*DATA_W +: DATA_W],
                      w_out3 = data_out_flat[3*DATA_W +: DATA_W];
    reg [255:0] cur_test = "idle";      // name of the running test (ASCII)
    reg [1023:0] vcd_name;

    integer errors = 0, checks = 0, tests = 0;
    integer test_errors;

    // ------------------------------------------------------------------
    // Golden model (intended behaviour: sign-correct difference, same LUT)
    // ------------------------------------------------------------------
    reg [15:0] lut [0:31];
    initial begin
        lut[0]=16'hFFFF; lut[1]=16'hF0A0; lut[2]=16'hE2C0; lut[3]=16'hD580;
        lut[4]=16'hC8E0; lut[5]=16'hBCC0; lut[6]=16'hB140; lut[7]=16'hA640;
        lut[8]=16'h9BC0; lut[9]=16'h91A0; lut[10]=16'h8800; lut[11]=16'h7EC0;
        lut[12]=16'h75E0; lut[13]=16'h6D60; 
        lut[14]=16'h6540; lut[15]=16'h5D80; lut[16]=16'h5620; lut[17]=16'h4F20;
        lut[18]=16'h4880; lut[19]=16'h4220; lut[20]=16'h3C20; lut[21]=16'h3680;
        lut[22]=16'h3120; lut[23]=16'h2C00; lut[24]=16'h2720; lut[25]=16'h2280;
        lut[26]=16'h1E20; lut[27]=16'h1A00; lut[28]=16'h1620; lut[29]=16'h1280;
        lut[30]=16'h0F20; lut[31]=16'h0C00;
    end

    function [15:0] g_exp;
        input integer d;            // d = x_i - x_max (<= 0 for correct model)
        integer idx;
        begin
            if (d >= 0)          g_exp = 16'hFFFF;
            else if (d < -8192)  g_exp = 16'h0001;
            else begin
                idx = (-d) >> 7;
                if (idx > 63) idx = 63;
                g_exp = (idx < 32) ? lut[idx] : 16'h0400;
            end
        end
    endfunction

    reg [15:0] exp_gold [0:N-1];
    reg [15:0] out_gold [0:N-1];
    integer    xs [0:N-1];

    task compute_golden;
        input [N*DATA_W-1:0] vec;
        integer k, mx;
        reg [31:0] s;
        begin
            for (k = 0; k < N; k = k + 1)
                xs[k] = $signed(vec[k*DATA_W +: DATA_W]);
            mx = xs[0];
            for (k = 1; k < N; k = k + 1) if (xs[k] > mx) mx = xs[k];
            s = 0;
            for (k = 0; k < N; k = k + 1) begin
                exp_gold[k] = g_exp(xs[k] - mx);
                s = s + exp_gold[k];
            end
            for (k = 0; k < N; k = k + 1)
                out_gold[k] = (s != 0) ? ((exp_gold[k] * 32'd65536) / s) : 16'd0;
        end
    endtask

    // ------------------------------------------------------------------
    // Drive one transaction and check it
    // ------------------------------------------------------------------
    task run_vec;
        input [N*DATA_W-1:0] vec;
        input [255:0]        name;   // up to 32 chars
        integer k, cyc, sum_out, j;
        reg [15:0] got;
        reg saw_busy_low;
        begin
            tests = tests + 1;
            test_errors = 0;
            cur_test = name;
            compute_golden(vec);

            @(negedge clk);
            data_in_flat = vec;
            start = 1;
            @(posedge clk);            // edge that samples start in IDLE
            #1; start = 0;             // drop start after being sampled
            cyc = 1; saw_busy_low = 0;
            if (!busy) begin
                // busy is registered; should be high right after the sampling edge
                $display("  [%0s] busy not high after start", name); test_errors = test_errors + 1;
            end
            while (!done && cyc < 200) begin
                @(posedge clk); #1; cyc = cyc + 1;
                if (!done && !busy) saw_busy_low = 1;
            end
            checks = checks + 1;
            if (!done) begin
                $display("  [%0s] TIMEOUT waiting for done", name); test_errors = test_errors + 1;
            end else begin
                // latency
                checks = checks + 1;
                if (cyc != LAT) begin
                    $display("  [%0s] latency %0d edges, expected %0d", name, cyc, LAT);
                    test_errors = test_errors + 1;
                end
                // busy must drop together with/after done
                checks = checks + 1;
                if (saw_busy_low) begin
                    $display("  [%0s] busy dropped before done", name); test_errors = test_errors + 1;
                end
                // data compare
                sum_out = 0;
                for (k = 0; k < N; k = k + 1) begin
                    got = data_out_flat[k*DATA_W +: DATA_W];
                    sum_out = sum_out + got;
                    checks = checks + 1;
                    if (got !== out_gold[k]) begin
                        $display("  [%0s] out[%0d] = %0d (0x%04h), golden = %0d (0x%04h)  (x=%0d)",
                                 name, k, got, got, out_gold[k], out_gold[k], xs[k]);
                        test_errors = test_errors + 1;
                    end
                end
                // property: sum of probabilities ~ 1.0 (65536) within N LSBs
                checks = checks + 1;
                if (sum_out > 65536 || sum_out < 65536 - N) begin
                    $display("  [%0s] sum of outputs = %0d (expected ~65536)", name, sum_out);
                    test_errors = test_errors + 1;
                end
                // property: monotonic - bigger input never gives smaller output
                for (k = 0; k < N; k = k + 1)
                    for (j = 0; j < N; j = j + 1)
                        if (xs[k] > xs[j]) begin
                            checks = checks + 1;
                            if (data_out_flat[k*DATA_W +: DATA_W] < data_out_flat[j*DATA_W +: DATA_W]) begin
                                $display("  [%0s] monotonicity violated: x[%0d]=%0d > x[%0d]=%0d but out %0d < %0d",
                                         name, k, xs[k], j, xs[j],
                                         data_out_flat[k*DATA_W +: DATA_W], data_out_flat[j*DATA_W +: DATA_W]);
                                test_errors = test_errors + 1;
                            end
                        end
            end
            // return to idle: start is already low
            @(posedge clk); #1;
            @(posedge clk); #1;
            cur_test = "idle";
            checks = checks + 2;
            if (done)  begin $display("  [%0s] done stuck high after start released", name); test_errors = test_errors + 1; end
            if (busy)  begin $display("  [%0s] busy stuck high in idle", name);              test_errors = test_errors + 1; end

            if (test_errors == 0) $display("PASS  %0s", name);
            else                  $display("FAIL  %0s  (%0d errors)", name, test_errors);
            errors = errors + test_errors;
        end
    endtask

    function [N*DATA_W-1:0] pack4;
        input integer a, b, c, d;
        begin
            pack4 = {d[15:0], c[15:0], b[15:0], a[15:0]};
        end
    endfunction

    integer r, n_rand;
    reg [N*DATA_W-1:0] rv;
    integer seed = 32'hC0FFEE;
    reg [255:0] nm;

    initial begin
        // usage: vvp sim +VCD=waves.vcd   (default: softmax_tb.vcd)
        if (!$value$plusargs("VCD=%s", vcd_name)) vcd_name = "softmax_tb.vcd";
        $dumpfile(vcd_name);
        $dumpvars(0, tb_softmax_accelerator);

        // ---------------- Reset behaviour ----------------
        #(2*CLK_P);
        checks = checks + 3;
        if (done !== 1'b0 || busy !== 1'b0 || data_out_flat !== 0) begin
            $display("FAIL  reset state: done=%b busy=%b out=%h", done, busy, data_out_flat);
            errors = errors + 1;
        end else $display("PASS  reset state");
        rst_n = 1;
        repeat (2) @(posedge clk);

        // ---------------- Directed tests ----------------
        run_vec(pack4(0,0,0,0),               "all zeros");
        run_vec(pack4(500,500,500,500),       "all equal positive");
        run_vec(pack4(-500,-500,-500,-500),   "all equal negative");
        run_vec(pack4(0,128,256,384),         "ascending small steps");
        run_vec(pack4(384,256,128,0),         "descending small steps");
        run_vec(pack4(1000,0,0,0),            "one dominant (+)");
        run_vec(pack4(20000,0,0,0),           "huge gap -> floor exp");
        run_vec(pack4(0,0,0,5000),            "max in last slot");
        run_vec(pack4(100,200,300,400),       "all positive");
        run_vec(pack4(-100,-200,-300,-400),   "all negative");
        run_vec(pack4(-100,100,0,50),         "mixed sign small");
        run_vec(pack4(-1,1,-1,1),             "mixed sign +-1");
        run_vec(pack4(-32768,32767,0,0),      "INT16 extremes");
        run_vec(pack4(32767,32767,32767,32767),"all INT16 max");
        run_vec(pack4(-32768,-32768,-32768,-32768),"all INT16 min");
        run_vec(pack4(0,-127,-128,-129),      "LUT bucket boundary 127/128");
        run_vec(pack4(0,-8063,-8064,-8191),   "LUT upper buckets");
        run_vec(pack4(0,-8192,-8193,-8200),   "diff -8192 boundary");
        run_vec(pack4(0,-4096,-2048,-1024),   "mid-range diffs");
        run_vec(pack4(-5000,-5000,3000,3000), "two-way tie");

        // ---------------- Random tests ----------------
        n_rand = 150;
        for (r = 0; r < n_rand; r = r + 1) begin
            rv = {$random(seed), $random(seed)};
            case (r % 3)
                0: rv = {rv[63:0]};                                   // full range
                1: begin                                              // small positive range
                       rv = { {1'b0,rv[62:48]}>>3, {1'b0,rv[46:32]}>>3, {1'b0,rv[30:16]}>>3, {1'b0,rv[14:0]}>>3 };
                   end
                2: begin                                              // small signed range (+-2048)
                       rv = { {{5{rv[63]}},rv[58:48]}, {{5{rv[47]}},rv[42:32]},
                              {{5{rv[31]}},rv[26:16]}, {{5{rv[15]}},rv[10:0]} };
                   end
            endcase
            $sformat(nm, "random %0d", r);
            // keep random output quiet on pass: temporarily rely on summary
            run_vec(rv, nm);
        end

        // ---------------- Protocol tests ----------------
        // 1) Back-to-back with start held high through done (should stay in DONE)
        $display("--- protocol: start held high ---");
        @(negedge clk);
        data_in_flat = pack4(0,128,256,384);
        start = 1;
        repeat (LAT + 6) @(posedge clk);
        #1;
        checks = checks + 1;
        if (!done) begin $display("FAIL  done should remain high while start held"); errors = errors + 1; end
        else $display("PASS  done held while start held high");
        start = 0;
        repeat (3) @(posedge clk); #1;
        checks = checks + 1;
        if (done || busy) begin $display("FAIL  did not return to idle"); errors = errors + 1; end
        else $display("PASS  returned to idle after start released");

        // 2) Input changes during computation must not affect result (inputs are latched)
        $display("--- protocol: input latched at start ---");
        tests = tests + 1;
        compute_golden(pack4(0,128,256,384));
        @(negedge clk);
        data_in_flat = pack4(0,128,256,384);
        start = 1;
        @(posedge clk); #1; start = 0;
        data_in_flat = pack4(3000,-3000,1,2);   // scramble
        while (!done) @(posedge clk);
        #1;
        begin : latch_chk
            integer k, e; e = 0;
            for (k = 0; k < N; k = k + 1) begin
                checks = checks + 1;
                if (data_out_flat[k*DATA_W +: DATA_W] !== out_gold[k]) e = e + 1;
            end
            if (e) begin $display("FAIL  inputs not latched (%0d mismatches)", e); errors = errors + e; end
            else   $display("PASS  inputs latched at start");
        end
        repeat (3) @(posedge clk);

        // 3) Asynchronous reset in the middle of an operation
        $display("--- protocol: reset mid-operation ---");
        tests = tests + 1;
        @(negedge clk);
        data_in_flat = pack4(10,20,30,40);
        start = 1;
        @(posedge clk); #1; start = 0;
        repeat (6) @(posedge clk);
        #2 rst_n = 0;
        #1;
        checks = checks + 1;
        if (busy !== 0 || done !== 0 || data_out_flat !== 0) begin
            $display("FAIL  async reset did not clear outputs"); errors = errors + 1;
        end else $display("PASS  async reset clears outputs");
        repeat (2) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);
        // after reset a normal run must work
        run_vec(pack4(0,-300,-600,-900),      "post-reset run");

        // ---------------- Summary ----------------
        $display("======================================================");
        $display("Tests run: %0d   Checks: %0d   Errors: %0d", tests, checks, errors);
        if (errors == 0) $display("RESULT: ALL TESTS PASSED");
        else             $display("RESULT: FAILURES DETECTED");
        $display("======================================================");
        $finish;
    end

    // global watchdog
    initial begin
        #5_000_000;
        $display("WATCHDOG TIMEOUT");
        $finish;
    end
endmodule
