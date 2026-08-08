`timescale 1ns/1ps

module tb_channel_model_pipeline;
    localparam int ROWS = 9;
    localparam int COLS = 9;
    localparam int CELLS = ROWS * COLS;
    localparam int SRC0_WORD = 'h0400;
    localparam int SRC1_WORD = 'h0800;
    localparam int DST_WORD  = 'h0c00;
    localparam int SPARSE_WORD = 'h1000;

    logic clk = 0;
    logic reset_n = 0;
    logic [6:0] avs_address;
    logic avs_read;
    logic avs_write;
    logic [31:0] avs_writedata;
    logic [3:0] avs_byteenable;
    logic [31:0] avs_readdata;
    logic avs_waitrequest;
    logic [31:0] dma_address;
    logic dma_read;
    logic dma_write;
    logic [31:0] dma_writedata;
    logic [3:0] dma_byteenable;
    logic dma_waitrequest;
    logic [31:0] dma_readdata;
    logic dma_readdatavalid;
    logic [31:0] fp_mul_a, fp_mul_b, fp_mul_q;
    logic [31:0] fp_add_a, fp_add_b, fp_add_q;
    logic [31:0] fp_div_a, fp_div_b, fp_div_q;

    logic [31:0] memory [0:16383];
    logic [31:0] weight_host [0:80];
    logic [31:0] denominator_host [0:80];
    logic [31:0] altitude_h_host [0:31];
    logic [31:0] altitude_l_host [0:31];
    logic read_pending;
    logic [31:0] read_address_q;
    integer cycle_counter;

    always #5 clk = ~clk;

    channel_model_pipeline dut (.*);
    channel_system_fp_mul fp_mul (
        .a(fp_mul_a), .b(fp_mul_b), .q(fp_mul_q),
        .clk(clk), .areset(~reset_n));
    channel_system_fp_add fp_add (
        .a(fp_add_a), .b(fp_add_b), .q(fp_add_q),
        .clk(clk), .areset(~reset_n));
    channel_system_fp_div fp_div (
        .a(fp_div_a), .b(fp_div_b), .q(fp_div_q),
        .clk(clk), .areset(~reset_n));

    function automatic logic [31:0] fp_mul_host(
        input logic [31:0] a, input logic [31:0] b);
        shortreal ar, br, qr;
        begin
            ar = $bitstoshortreal(a);
            br = $bitstoshortreal(b);
            qr = ar * br;
            fp_mul_host = $shortrealtobits(qr);
        end
    endfunction

    function automatic logic [31:0] fp_add_host(
        input logic [31:0] a, input logic [31:0] b);
        shortreal ar, br, qr;
        begin
            ar = $bitstoshortreal(a);
            br = $bitstoshortreal(b);
            qr = ar + br;
            fp_add_host = $shortrealtobits(qr);
        end
    endfunction

    function automatic logic [31:0] fp_div_host(
        input logic [31:0] a, input logic [31:0] b);
        shortreal ar, br, qr;
        begin
            ar = $bitstoshortreal(a);
            br = $bitstoshortreal(b);
            qr = ar / br;
            fp_div_host = $shortrealtobits(qr);
        end
    endfunction

    function automatic int edge_limit_low(input int cls);
        edge_limit_low = cls < 4 ? -cls : -4;
    endfunction

    function automatic int edge_limit_high(input int cls);
        edge_limit_high = cls > 4 ? 8 - cls : 4;
    endfunction

    always_comb dma_waitrequest = (cycle_counter[3:0] == 4'h7);

    always @(posedge clk) begin
        cycle_counter <= cycle_counter + 1;
        dma_readdatavalid <= 0;
        if (read_pending) begin
            dma_readdata <= memory[read_address_q[15:2]];
            dma_readdatavalid <= 1;
            read_pending <= 0;
        end
        if (dma_read && !dma_waitrequest) begin
            read_pending <= 1;
            read_address_q <= dma_address;
        end
        if (dma_write && !dma_waitrequest)
            memory[dma_address[15:2]] <= dma_writedata;
    end

    task automatic csr_write(input int address, input logic [31:0] value);
        begin
            @(negedge clk);
            avs_address = address;
            avs_writedata = value;
            avs_write = 1;
            @(negedge clk);
            avs_write = 0;
        end
    endtask

    task automatic wait_done;
        integer timeout;
        begin
            timeout = 0;
            while (!dut.done_sticky && !dut.error_sticky) begin
                @(posedge clk);
                timeout++;
                if (timeout > 400000)
                    $fatal(1, "pipeline timeout state=%0d", dut.state);
            end
            if (dut.error_sticky)
                $fatal(1, "pipeline reported error");
        end
    endtask

    task automatic program_filter_tables;
        integer tr, tc, vc, hc, di, dj, cls;
        real distance;
        shortreal weight, denominator;
        begin
            for (tr = 0; tr < 9; tr++) begin
                for (tc = 0; tc < 9; tc++) begin
                    di = tr - 4;
                    dj = tc - 4;
                    distance = $sqrt(real'(di*di + dj*dj));
                    weight = $exp(-distance / 4.0);
                    weight_host[tr*9+tc] = $shortrealtobits(weight);
                    csr_write(11, tr*9+tc);
                    csr_write(12, weight_host[tr*9+tc]);
                end
            end
            for (vc = 0; vc < 9; vc++) begin
                for (hc = 0; hc < 9; hc++) begin
                    denominator = 0.0;
                    for (tr = 0; tr < 9; tr++) begin
                        for (tc = 0; tc < 9; tc++) begin
                            di = tr - 4;
                            dj = tc - 4;
                            if (di >= edge_limit_low(vc) &&
                                di <= edge_limit_high(vc) &&
                                dj >= edge_limit_low(hc) &&
                                dj <= edge_limit_high(hc))
                                denominator = denominator +
                                    $bitstoshortreal(weight_host[tr*9+tc]);
                        end
                    end
                    cls = vc*9+hc;
                    denominator_host[cls] = $shortrealtobits(denominator);
                    csr_write(13, cls);
                    csr_write(14, denominator_host[cls]);
                end
            end
        end
    endtask

    task automatic check_filter;
        integer row, col, tr, tc, vc, hc, sr, sc;
        logic [31:0] accumulator, product, expected;
        begin
            for (row = 0; row < ROWS; row++) begin
                vc = row < 4 ? row : (row >= ROWS-4 ?
                     8-(ROWS-1-row) : 4);
                for (col = 0; col < COLS; col++) begin
                    hc = col < 4 ? col : (col >= COLS-4 ?
                         8-(COLS-1-col) : 4);
                    accumulator = 32'd0;
                    for (tr = 0; tr < 9; tr++) begin
                        for (tc = 0; tc < 9; tc++) begin
                            sr = row + tr - 4;
                            sc = col + tc - 4;
                            if (sr >= 0 && sr < ROWS &&
                                sc >= 0 && sc < COLS) begin
                                product = fp_mul_host(
                                    weight_host[tr*9+tc],
                                    memory[SRC0_WORD+sr*COLS+sc]);
                                accumulator = fp_add_host(accumulator, product);
                            end
                        end
                    end
                    expected = fp_div_host(
                        accumulator, denominator_host[vc*9+hc]);
                    if (memory[DST_WORD+row*COLS+col] !== expected)
                        $fatal(1,
                            "filter mismatch r=%0d c=%0d got=%h expected=%h",
                            row, col, memory[DST_WORD+row*COLS+col], expected);
                end
            end
        end
    endtask

    task automatic check_filter_cell(input integer row, input integer col);
        integer tr, tc, vc, hc, sr, sc;
        logic [31:0] accumulator, product, expected;
        begin
            vc = row < 4 ? row : (row >= ROWS-4 ?
                 8-(ROWS-1-row) : 4);
            hc = col < 4 ? col : (col >= COLS-4 ?
                 8-(COLS-1-col) : 4);
            accumulator = 32'd0;
            for (tr = 0; tr < 9; tr++) begin
                for (tc = 0; tc < 9; tc++) begin
                    sr = row + tr - 4;
                    sc = col + tc - 4;
                    if (sr >= 0 && sr < ROWS && sc >= 0 && sc < COLS) begin
                        product = fp_mul_host(weight_host[tr*9+tc],
                            memory[SRC0_WORD+sr*COLS+sc]);
                        accumulator = fp_add_host(accumulator, product);
                    end
                end
            end
            expected = fp_div_host(accumulator,
                                   denominator_host[vc*9+hc]);
            if (memory[DST_WORD+row*COLS+col] !== expected)
                $fatal(1, "sparse filter mismatch r=%0d c=%0d", row, col);
        end
    endtask

    initial begin
        integer i, layer;
        shortreal value, wh, wl;
        logic [31:0] product_h, product_l, expected;
        avs_address = 0;
        avs_read = 0;
        avs_write = 0;
        avs_writedata = 0;
        avs_byteenable = 4'hf;
        dma_readdata = 0;
        dma_readdatavalid = 0;
        read_pending = 0;
        read_address_q = 0;
        cycle_counter = 0;
        repeat (8) @(posedge clk);
        reset_n = 1;

        program_filter_tables();
        for (i = 0; i < CELLS; i++) begin
            value = shortreal'(i - 40) * 0.125;
            memory[SRC0_WORD+i] = $shortrealtobits(value);
        end
        csr_write(3, 1);
        csr_write(4, SRC0_WORD << 2);
        csr_write(6, DST_WORD << 2);
        csr_write(7, (ROWS << 16) | COLS);
        csr_write(2, 1);
        wait_done();
        check_filter();

        csr_write(2, 2);
        for (i = 0; i < CELLS; i++) memory[DST_WORD+i] = 32'hdeadbeef;
        memory[SPARSE_WORD] = (1 << 16) | 2;
        memory[SPARSE_WORD+1] = (7 << 16) | 6;
        csr_write(3, 3);
        csr_write(4, SRC0_WORD << 2);
        csr_write(6, DST_WORD << 2);
        csr_write(7, (ROWS << 16) | COLS);
        csr_write(18, SPARSE_WORD << 2);
        csr_write(19, 2);
        csr_write(2, 1);
        wait_done();
        check_filter_cell(1, 2);
        check_filter_cell(7, 6);
        if (memory[DST_WORD] !== 32'hdeadbeef)
            $fatal(1, "sparse filter overwrote an unselected cell");

        csr_write(2, 2);
        for (layer = 0; layer < 5; layer++) begin
            wh = shortreal'(layer) / 4.0;
            wl = shortreal'(4-layer) / 4.0;
            altitude_h_host[layer] = $shortrealtobits(wh);
            altitude_l_host[layer] = $shortrealtobits(wl);
            csr_write(15, layer);
            csr_write(16, altitude_h_host[layer]);
            csr_write(17, altitude_l_host[layer]);
        end
        for (i = 0; i < 4; i++) begin
            value = -7.0 + shortreal'(i) * 0.31;
            memory[SRC0_WORD+i] = $shortrealtobits(value);
            value = 9.0 - shortreal'(i) * 0.27;
            memory[SRC1_WORD+i] = $shortrealtobits(value);
        end
        csr_write(3, 2);
        csr_write(4, SRC0_WORD << 2);
        csr_write(5, SRC1_WORD << 2);
        csr_write(6, DST_WORD << 2);
        csr_write(7, (2 << 16) | 2);
        csr_write(8, 5);
        csr_write(2, 1);
        wait_done();
        for (i = 0; i < 4; i++) begin
            for (layer = 0; layer < 5; layer++) begin
                product_h = fp_mul_host(memory[SRC1_WORD+i],
                                        altitude_h_host[layer]);
                product_l = fp_mul_host(memory[SRC0_WORD+i],
                                        altitude_l_host[layer]);
                expected = fp_add_host(product_h, product_l);
                if (memory[DST_WORD+i*5+layer] !== expected)
                    $fatal(1,
                        "altitude mismatch cell=%0d layer=%0d got=%h expected=%h",
                        i, layer, memory[DST_WORD+i*5+layer], expected);
            end
        end
        csr_write(2, 2);
        for (i = 0; i < 20; i++) memory[DST_WORD+i] = 32'hdeadbeef;
        memory[SPARSE_WORD] = (1 << 16) | 1;
        csr_write(3, 4);
        csr_write(4, SRC0_WORD << 2);
        csr_write(5, SRC1_WORD << 2);
        csr_write(6, DST_WORD << 2);
        csr_write(7, (2 << 16) | 2);
        csr_write(8, 5);
        csr_write(18, SPARSE_WORD << 2);
        csr_write(19, 1);
        csr_write(2, 1);
        wait_done();
        for (layer = 0; layer < 5; layer++) begin
            product_h = fp_mul_host(memory[SRC1_WORD+3],
                                    altitude_h_host[layer]);
            product_l = fp_mul_host(memory[SRC0_WORD+3],
                                    altitude_l_host[layer]);
            expected = fp_add_host(product_h, product_l);
            if (memory[DST_WORD+3*5+layer] !== expected)
                $fatal(1, "sparse altitude mismatch layer=%0d", layer);
        end
        if (memory[DST_WORD] !== 32'hdeadbeef)
            $fatal(1, "sparse altitude overwrote an unselected cell");

        csr_write(2, 2);
        for (i = 0; i < 257; i++) memory[DST_WORD+i] = 32'hdeadbeef;
        csr_write(3, 5);
        csr_write(4, 256);              // word count
        csr_write(6, DST_WORD << 2);    // destination base
        csr_write(2, 1);
        wait_done();
        for (i = 0; i < 256; i++) begin
            if (memory[DST_WORD+i] !== 32'd0)
                $fatal(1, "zero-fill mismatch word=%0d", i);
        end
        if (memory[DST_WORD+256] !== 32'hdeadbeef)
            $fatal(1, "zero-fill wrote beyond requested range");
        $display("PASS: IEEE float32 full/sparse pipeline and zero-fill");
        $finish;
    end
endmodule
