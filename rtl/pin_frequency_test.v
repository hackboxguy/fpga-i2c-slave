// pin_frequency_test.v - Test bitstream to verify pin assignments
// LED: 1Hz, SCL: 10Hz, SDA: 100Hz. Use an oscilloscope to measure each pin
// and confirm the constraint mapping. (Module: pin_frequency_test_top.)
//
// Each output uses its own counter that resets at the intended terminal count,
// so the frequencies are exact. (The previous version compared low slices of a
// single free-running counter, which retriggered on powers of two and produced
// ~0.745Hz / ~5.96Hz / ~95.4Hz instead of 1/10/100Hz.)

module pin_frequency_test_top (
    input clk_p,        // 50MHz differential clock positive (C12)
    input clk_n,        // 50MHz differential clock negative (C11)
    output scl,         // OUTPUT for frequency test (R14)
    inout sda,          // Driven as OUTPUT in this test (T14)
    output led          // LED output (M18)
);

    // Differential clock buffer
    wire clk;

    IBUFDS #(
        .DIFF_TERM("FALSE"),
        .IBUF_LOW_PWR("FALSE")
    ) ibufds_clk (
        .O(clk),
        .I(clk_p),
        .IB(clk_n)
    );

    // LED: 1 Hz -> toggle every 25,000,000 cycles (0.5 s) at 50 MHz
    reg [24:0] led_cnt = 25'd0;
    reg        led_out = 1'b0;
    always @(posedge clk) begin
        if (led_cnt == 25'd24_999_999) begin
            led_cnt <= 25'd0;
            led_out <= ~led_out;
        end else begin
            led_cnt <= led_cnt + 1'b1;
        end
    end
    assign led = led_out;

    // SCL: 10 Hz -> toggle every 2,500,000 cycles (0.05 s)
    reg [21:0] scl_cnt = 22'd0;
    reg        scl_out = 1'b0;
    always @(posedge clk) begin
        if (scl_cnt == 22'd2_499_999) begin
            scl_cnt <= 22'd0;
            scl_out <= ~scl_out;
        end else begin
            scl_cnt <= scl_cnt + 1'b1;
        end
    end
    assign scl = scl_out;

    // SDA: 100 Hz -> toggle every 250,000 cycles (0.005 s)
    reg [17:0] sda_cnt = 18'd0;
    reg        sda_out = 1'b0;
    always @(posedge clk) begin
        if (sda_cnt == 18'd249_999) begin
            sda_cnt <= 18'd0;
            sda_out <= ~sda_out;
        end else begin
            sda_cnt <= sda_cnt + 1'b1;
        end
    end
    assign sda = sda_out;

endmodule
