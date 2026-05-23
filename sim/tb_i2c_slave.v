// tb_i2c_slave.v - Self-checking testbench for the I2C slave core.
//
// Models an open-drain I2C master (bit-banged) against version_i2c_slave +
// version_storage. The core now uses a split SDA interface (sda_i/sda_o/sda_oe)
// and the open-drain combine lives here, exactly as in the top-level wrappers.
//
// Coverage: wrong-address NACK, address ACK, full 16-byte page-0 (version) read
// (expected values derived from version_config.vh so it survives timestamp
// rebuilds), page-0 pointer wrap 0x0F->0x00, two-byte page addressing, unknown
// page reads as 0xFF, page-1 config write + read-back, and page-0 write-protect.
//
// Run with `make sim` or:
//   iverilog -g2012 -I ../include -o /tmp/tb.out tb_i2c_slave.v \
//            ../rtl/version_i2c_slave.v ../rtl/version_storage.v && vvp /tmp/tb.out
`timescale 1ns/1ps
`include "version_config.vh"

module tb_i2c_slave;

    // ---- DUT clock ----------------------------------------------------------
    reg clk = 1'b0;
    always #10 clk = ~clk;          // 50 MHz (20 ns period)

    // ---- I2C bus model (open-drain + pull-ups) ------------------------------
    reg  scl = 1'b1;                // master drives SCL push-pull (no stretching)
    reg  m_sda_oe = 1'b0;           // 1 = master pulls SDA low, 0 = release
    wire dut_sda_o, dut_sda_oe;     // from the core's split SDA outputs
    wire sda;
    pullup(sda);                    // bus pull-up resistor
    // Open-drain wired-AND of master and slave (each only ever pulls low).
    assign sda = (m_sda_oe || (dut_sda_oe && !dut_sda_o)) ? 1'b0 : 1'bz;

    // ---- DUT ----------------------------------------------------------------
    wire [2:0]  version_addr;
    wire [15:0] version_data;
    wire        led;
    wire [7:0]  brightness_value;
    wire [7:0]  contrast_value;

    version_storage u_storage (
        .clk     (clk),
        .addr    (version_addr),
        .data_out(version_data)
    );

    version_i2c_slave u_dut (
        .clk             (clk),
        .scl             (scl),
        .sda_i           (sda),
        .sda_o           (dut_sda_o),
        .sda_oe          (dut_sda_oe),
        .version_addr    (version_addr),
        .version_data    (version_data),
        .led             (led),
        .brightness_value(brightness_value),
        .contrast_value  (contrast_value)
    );

    // ---- Timing -------------------------------------------------------------
    localparam HALF = 2000;         // SCL half-period (ns) -> 250 kHz
    localparam ADDR_W = {`I2C_SLAVE_ADDRESS, 1'b0};   // write address byte
    localparam ADDR_R = {`I2C_SLAVE_ADDRESS, 1'b1};   // read  address byte

    // Expected page-0 contents, derived from the config header (matches the
    // version_storage map: 8 x 16-bit, big-endian byte order).
    reg [7:0] exp_p0 [0:15];
    initial begin
        {exp_p0[0],  exp_p0[1]}  = `VERSION_MAGIC_START;
        {exp_p0[2],  exp_p0[3]}  = {`VERSION_MAJOR, `VERSION_MINOR};
        {exp_p0[4],  exp_p0[5]}  = `BUILD_NUMBER;
        {exp_p0[6],  exp_p0[7]}  = `GIT_COMMIT_HASH_HI;
        {exp_p0[8],  exp_p0[9]}  = `GIT_COMMIT_HASH_LO;
        {exp_p0[10], exp_p0[11]} = `BUILD_TIMESTAMP_HI;
        {exp_p0[12], exp_p0[13]} = `BUILD_TIMESTAMP_LO;
        {exp_p0[14], exp_p0[15]} = `VERSION_MAGIC_END;
    end

    integer errors = 0;

    task check8(input [255:0] name, input [7:0] got, input [7:0] exp);
    begin
        if (got === exp)
            $display("  PASS: %0s = 0x%02x", name, got);
        else begin
            $display("  FAIL: %0s = 0x%02x (expected 0x%02x)", name, got, exp);
            errors = errors + 1;
        end
    end
    endtask

    task check_bit(input [255:0] name, input got, input exp);
    begin
        if (got === exp)
            $display("  PASS: %0s = %b", name, got);
        else begin
            $display("  FAIL: %0s = %b (expected %b)", name, got, exp);
            errors = errors + 1;
        end
    end
    endtask

    // ---- I2C master primitives (open-drain) ---------------------------------
    task wr_bit(input b);
    begin
        m_sda_oe = b ? 1'b0 : 1'b1;     // release for '1', pull low for '0'
        #HALF;  scl = 1'b1;  #HALF;  scl = 1'b0;
    end
    endtask

    task wr_byte(input [7:0] d);
        integer i;
    begin
        for (i = 7; i >= 0; i = i - 1) wr_bit(d[i]);
    end
    endtask

    // Clock the 9th bit and sample the slave's ACK (0 = ACK, 1 = NACK).
    task rd_ack(output a);
    begin
        m_sda_oe = 1'b0;                // release so slave can drive ACK
        #HALF;  scl = 1'b1;  #(HALF/2);
        a = sda;
        #(HALF/2);  scl = 1'b0;
    end
    endtask

    // Read a byte from the slave, then send master ACK (do_ack=1) or NACK (0).
    task rd_byte(output [7:0] d, input do_ack);
        integer i;
    begin
        d = 8'h00;
        m_sda_oe = 1'b0;               // slave drives data
        for (i = 0; i < 8; i = i + 1) begin
            #HALF;  scl = 1'b1;  #(HALF/2);
            d = {d[6:0], sda};
            #(HALF/2);  scl = 1'b0;
        end
        m_sda_oe = do_ack ? 1'b1 : 1'b0;
        #HALF;  scl = 1'b1;  #HALF;  scl = 1'b0;
        m_sda_oe = 1'b0;
    end
    endtask

    task i2c_start;
    begin
        m_sda_oe = 1'b0;  scl = 1'b1;  #HALF;   // idle high
        m_sda_oe = 1'b1;  #HALF;                // SDA fall while SCL high = START
        scl = 1'b0;       #HALF;
    end
    endtask

    task i2c_rstart;
    begin
        m_sda_oe = 1'b0;  #HALF;                // SDA high, SCL low
        scl = 1'b1;       #HALF;
        m_sda_oe = 1'b1;  #HALF;                // SDA fall while SCL high = rSTART
        scl = 1'b0;       #HALF;
    end
    endtask

    task i2c_stop;
    begin
        m_sda_oe = 1'b1;  #HALF;                // SDA low, SCL low
        scl = 1'b1;       #HALF;
        m_sda_oe = 1'b0;  #HALF;                // SDA rise while SCL high = STOP
    end
    endtask

    // ---- Test sequence ------------------------------------------------------
    reg a;
    reg [7:0] d0, d1;
    integer i;

    initial begin
        $dumpfile("/tmp/tb_i2c_slave.vcd");
        $dumpvars(0, tb_i2c_slave);

        // Hold idle until the power-on reset counter releases (>64 clk).
        #4000;

        // -- Test 1: wrong address must NACK ---------------------------------
        $display("[Test 1] Wrong address (0x10) -> expect NACK");
        i2c_start;
        wr_byte(8'h20);              // addr 0x10, not the slave address
        rd_ack(a);
        check_bit("wrong-addr ack", a, 1'b1);   // 1 = NACK
        i2c_stop;  #HALF;

        // -- Test 2: page 0 sequential read (first 4 bytes) ------------------
        $display("[Test 2] Page 0 sequential read from reg 0x00 (first 4 bytes)");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("regaddr ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b1);  check8("p0[0] magic_hi", d0, exp_p0[0]);
        rd_byte(d0, 1'b1);  check8("p0[1] magic_lo", d0, exp_p0[1]);
        rd_byte(d0, 1'b1);  check8("p0[2] major",    d0, exp_p0[2]);
        rd_byte(d0, 1'b0);  check8("p0[3] minor",    d0, exp_p0[3]);
        i2c_stop;  #HALF;

        // -- Test 3: full 16-byte page-0 read --------------------------------
        $display("[Test 3] Page 0 full 16-byte read");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("regaddr ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        for (i = 0; i < 16; i = i + 1) begin
            rd_byte(d0, (i == 15) ? 1'b0 : 1'b1);   // NACK on last
            check8({"p0 byte ", 8'h30 + i[7:0]}, d0, exp_p0[i]);
        end
        i2c_stop;  #HALF;

        // -- Test 4: page-0 pointer wrap 0x0F -> 0x00 ------------------------
        $display("[Test 4] Page 0 wrap 0x0F -> 0x00");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h0F);   rd_ack(a);  check_bit("regaddr ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b1);  check8("p0[0x0F]",       d0, exp_p0[15]);
        rd_byte(d1, 1'b0);  check8("wrap -> p0[0x00]", d1, exp_p0[0]);
        i2c_stop;  #HALF;

        // -- Test 5: unknown page reads as 0xFF ------------------------------
        $display("[Test 5] Unknown page (0x05) reads as 0xFF");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h05);   rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b0);  check8("unknown page byte", d0, 8'hFF);
        i2c_stop;  #HALF;

        // -- Test 6: page 1 config write -------------------------------------
        $display("[Test 6] Page 1 write: brightness=0xAA, contrast=0xBB");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h01);   rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        wr_byte(8'hAA);   rd_ack(a);  check_bit("brightness ack", a, 1'b0);
        wr_byte(8'hBB);   rd_ack(a);  check_bit("contrast ack", a, 1'b0);
        i2c_stop;  #HALF;
        check8("brightness_value reg", brightness_value, 8'hAA);
        check8("contrast_value reg",   contrast_value,   8'hBB);

        // -- Test 7: page 1 read-back ---------------------------------------
        $display("[Test 7] Page 1 read-back of config registers");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h01);   rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b1);  check8("readback brightness", d0, 8'hAA);
        rd_byte(d1, 1'b0);  check8("readback contrast",   d1, 8'hBB);
        i2c_stop;  #HALF;

        // -- Test 8: page-0 is write-protected -------------------------------
        $display("[Test 8] Page 0 write is ignored (read-only version data)");
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        wr_byte(8'h5A);   rd_ack(a);  check_bit("data byte ack", a, 1'b0);
        i2c_stop;  #HALF;
        // Read back page-0 reg 0; must be unchanged.
        i2c_start;
        wr_byte(ADDR_W);  rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h00);   rd_ack(a);  check_bit("regaddr ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);  rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b0);  check8("p0[0] after write attempt", d0, exp_p0[0]);
        i2c_stop;  #HALF;

        // ---- Summary -------------------------------------------------------
        $display("");
        if (errors == 0)
            $display("==== ALL TESTS PASSED ====");
        else
            $display("==== %0d CHECK(S) FAILED ====", errors);
        $finish;
    end

    // Safety timeout so a logic bug can't hang the sim forever.
    initial begin
        #5_000_000;
        $display("ERROR: simulation timeout");
        $finish;
    end

endmodule
