// 50 MHz board oscillator to the 25 MHz VGA pixel clock.
module doomgpu_pixel_pll (
    input  wire refclk,
    input  wire reset,
    output wire outclk,
    output wire locked
);
    wire [4:0] pll_clocks;

    altpll pll (
        .inclk       ({1'b0, refclk}),
        .clk         (pll_clocks),
        .locked      (locked),
        .areset      (reset),
        .clkena      (6'b111111),
        .extclkena   (4'b1111),
        .fbin        (1'b1),
        .pfdena      (1'b1),
        .phasecounterselect (4'b1111),
        .phasestep   (1'b1),
        .phaseupdown (1'b1),
        .pllena      (1'b1),
        .scanaclr    (1'b0),
        .scanclk     (1'b0),
        .scanclkena  (1'b1),
        .scandata    (1'b0),
        .configupdate(1'b0)
    );

    assign outclk = pll_clocks[0];

    defparam pll.bandwidth_type         = "AUTO";
    defparam pll.clk0_divide_by         = 2;
    defparam pll.clk0_duty_cycle        = 50;
    defparam pll.clk0_multiply_by       = 1;
    defparam pll.clk0_phase_shift       = "0";
    defparam pll.compensate_clock       = "CLK0";
    defparam pll.inclk0_input_frequency = 20000;
    defparam pll.intended_device_family = "Cyclone V";
    defparam pll.operation_mode         = "NORMAL";
    defparam pll.pll_type               = "AUTO";
    defparam pll.port_activeclock       = "PORT_UNUSED";
    defparam pll.port_clkbad0           = "PORT_UNUSED";
    defparam pll.port_clkbad1           = "PORT_UNUSED";
    defparam pll.port_clkloss           = "PORT_UNUSED";
    defparam pll.port_clkswitch         = "PORT_UNUSED";
    defparam pll.port_enable0           = "PORT_UNUSED";
    defparam pll.port_enable1           = "PORT_UNUSED";
    defparam pll.port_fbout             = "PORT_UNUSED";
    defparam pll.port_scandataout       = "PORT_UNUSED";
    defparam pll.port_scandone          = "PORT_UNUSED";
    defparam pll.port_scanread          = "PORT_UNUSED";
    defparam pll.port_scanwrite         = "PORT_UNUSED";
    defparam pll.port_clk0              = "PORT_USED";
    defparam pll.port_locked            = "PORT_USED";
    defparam pll.width_clock            = 5;
endmodule
