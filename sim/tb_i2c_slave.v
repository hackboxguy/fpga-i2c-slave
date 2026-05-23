// tb_i2c_slave.v - Self-checking testbench for the I2C slave core.
//
// Models an open-drain I2C master (bit-banged) against version_i2c_slave +
// version_storage, exercising: wrong-address NACK, address-match ACK,
// sequential page-0 (version) reads, two-byte page addressing, page-1
// config write, and write-then-read-back. Run with `make -C .. sim` or:
//   iverilog -g2012 -I ../include -o /tmp/tb.out tb_i2c_slave.v \
//            ../rtl/version_i2c_slave.v ../rtl/version_storage.v && vvp /tmp/tb.out
`timescale 1ns/1ps

module tb_i2c_slave;

    // ---- DUT clock ----------------------------------------------------------
    reg clk = 1'b0;
    always #10 clk = ~clk;          // 50 MHz (20 ns period)

    // ---- I2C bus model (open-drain + pull-ups) ------------------------------
    reg  scl = 1'b1;                // master drives SCL push-pull (no stretching)
    wire sda;                       // bidirectional, open-drain
    reg  m_sda_oe = 1'b0;           // 1 = master pulls SDA low, 0 = release (Hi-Z)
    assign sda = m_sda_oe ? 1'b0 : 1'bz;
    pullup(sda);                    // bus pull-up resistor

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
        .sda             (sda),
        .scl             (scl),
        .version_addr    (version_addr),
        .version_data    (version_data),
        .led             (led),
        .brightness_value(brightness_value),
        .contrast_value  (contrast_value)
    );

    // ---- Timing -------------------------------------------------------------
    localparam HALF = 2000;         // SCL half-period (ns) -> 250 kHz
    localparam ADDR_W = 8'h74;      // (0x3A << 1) | 0  write
    localparam ADDR_R = 8'h75;      // (0x3A << 1) | 1  read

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
    reg [7:0] d0, d1, d2, d3;

    initial begin
        $dumpfile("/tmp/tb_i2c_slave.vcd");
        $dumpvars(0, tb_i2c_slave);

        // Hold idle until the power-on reset counter releases (>64 clk).
        #4000;

        // -- Test 1: wrong address must NACK ---------------------------------
        $display("[Test 1] Wrong address (0x10) -> expect NACK");
        i2c_start;
        wr_byte(8'h20);              // addr 0x10, not 0x3A
        rd_ack(a);
        check_bit("wrong-addr ack", a, 1'b1);   // 1 = NACK
        i2c_stop;
        #HALF;

        // -- Test 2: page 0 sequential version read --------------------------
        $display("[Test 2] Page 0 sequential read from reg 0x00");
        i2c_start;
        wr_byte(ADDR_W);            rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h00);            rd_ack(a);  check_bit("regaddr ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);            rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b1);          // ACK -> continue
        rd_byte(d1, 1'b1);
        rd_byte(d2, 1'b1);
        rd_byte(d3, 1'b0);          // NACK -> stop
        i2c_stop;
        check8("magic_start[15:8]", d0, 8'hAE);
        check8("magic_start[7:0]",  d1, 8'h25);
        check8("version_major",     d2, 8'h01);
        check8("version_minor",     d3, 8'h00);
        #HALF;

        // -- Test 3: page 1 config write (brightness, contrast) --------------
        $display("[Test 3] Page 1 write: brightness=0xAA, contrast=0xBB");
        i2c_start;
        wr_byte(ADDR_W);            rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h01);            rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);            rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        wr_byte(8'hAA);            rd_ack(a);  check_bit("brightness ack", a, 1'b0);
        wr_byte(8'hBB);            rd_ack(a);  check_bit("contrast ack", a, 1'b0);
        i2c_stop;
        #HALF;
        check8("brightness_value reg", brightness_value, 8'hAA);
        check8("contrast_value reg",   contrast_value,   8'hBB);

        // -- Test 4: page 1 read-back ---------------------------------------
        $display("[Test 4] Page 1 read-back of config registers");
        i2c_start;
        wr_byte(ADDR_W);            rd_ack(a);  check_bit("addr(W) ack", a, 1'b0);
        wr_byte(8'h01);            rd_ack(a);  check_bit("page byte ack", a, 1'b0);
        wr_byte(8'h00);            rd_ack(a);  check_bit("reg byte ack", a, 1'b0);
        i2c_rstart;
        wr_byte(ADDR_R);            rd_ack(a);  check_bit("addr(R) ack", a, 1'b0);
        rd_byte(d0, 1'b1);          // brightness
        rd_byte(d1, 1'b0);          // contrast (NACK last)
        i2c_stop;
        check8("readback brightness", d0, 8'hAA);
        check8("readback contrast",   d1, 8'hBB);
        #HALF;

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
        #2_000_000;
        $display("ERROR: simulation timeout");
        $finish;
    end

endmodule
