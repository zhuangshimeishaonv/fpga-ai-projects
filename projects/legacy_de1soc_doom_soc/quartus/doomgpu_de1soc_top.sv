// Production DE1-SoC top level.  Linux and Doom run only on the Cyclone V
// hard Cortex-A9 HPS; the FPGA fabric contains the DoomGPU and VGA scanout.
module doomgpu_de1soc_top (
    input  wire        CLOCK_50,

    output wire [14:0] HPS_DDR3_ADDR,
    output wire [2:0]  HPS_DDR3_BA,
    output wire        HPS_DDR3_CAS_N,
    output wire        HPS_DDR3_CKE,
    output wire        HPS_DDR3_CK_N,
    output wire        HPS_DDR3_CK_P,
    output wire        HPS_DDR3_CS_N,
    output wire [3:0]  HPS_DDR3_DM,
    inout  wire [31:0] HPS_DDR3_DQ,
    inout  wire [3:0]  HPS_DDR3_DQS_N,
    inout  wire [3:0]  HPS_DDR3_DQS_P,
    output wire        HPS_DDR3_ODT,
    output wire        HPS_DDR3_RAS_N,
    output wire        HPS_DDR3_RESET_N,
    input  wire        HPS_DDR3_RZQ,
    output wire        HPS_DDR3_WE_N,

    output wire        HPS_ENET_GTX_CLK,
    inout  wire        HPS_ENET_INT_N,
    output wire        HPS_ENET_MDC,
    inout  wire        HPS_ENET_MDIO,
    input  wire        HPS_ENET_RX_CLK,
    input  wire [3:0]  HPS_ENET_RX_DATA,
    input  wire        HPS_ENET_RX_DV,
    output wire [3:0]  HPS_ENET_TX_DATA,
    output wire        HPS_ENET_TX_EN,

    inout  wire [3:0]  HPS_FLASH_DATA,
    output wire        HPS_FLASH_DCLK,
    output wire        HPS_FLASH_NCSO,
    output wire        HPS_SD_CLK,
    inout  wire        HPS_SD_CMD,
    inout  wire [3:0]  HPS_SD_DATA,

    inout  wire        HPS_CONV_USB_N,
    input  wire        HPS_USB_CLKOUT,
    inout  wire [7:0]  HPS_USB_DATA,
    input  wire        HPS_USB_DIR,
    input  wire        HPS_USB_NXT,
    output wire        HPS_USB_STP,

    output wire        HPS_SPIM_CLK,
    input  wire        HPS_SPIM_MISO,
    output wire        HPS_SPIM_MOSI,
    inout  wire        HPS_SPIM_SS,
    input  wire        HPS_UART_RX,
    output wire        HPS_UART_TX,
    inout  wire        HPS_I2C1_SCLK,
    inout  wire        HPS_I2C1_SDAT,
    inout  wire        HPS_I2C2_SCLK,
    inout  wire        HPS_I2C2_SDAT,
    inout  wire        HPS_I2C_CONTROL,
    inout  wire        HPS_KEY,
    inout  wire        HPS_LED,
    inout  wire        HPS_LTC_GPIO,
    inout  wire        HPS_GSENSOR_INT,

    output wire [7:0]  VGA_R,
    output wire [7:0]  VGA_G,
    output wire [7:0]  VGA_B,
    output wire        VGA_HS,
    output wire        VGA_VS,
    output wire        VGA_BLANK_N,
    output wire        VGA_SYNC_N,
    output wire        VGA_CLK
);

    wire pixel_clk_25;
    wire pixel_pll_locked;
    reg [3:0] pixel_pll_reset_count = 4'b0000;
    wire pixel_pll_reset = ~&pixel_pll_reset_count;
    wire [7:0] vga_r_internal;
    wire [7:0] vga_g_internal;
    wire [7:0] vga_b_internal;
    wire vga_hs_internal;
    wire vga_vs_internal;
    wire vga_blank_n_internal;
    wire vga_sync_n_internal;

    always @(posedge CLOCK_50) begin
        if (pixel_pll_reset)
            pixel_pll_reset_count <= pixel_pll_reset_count + 1'b1;
    end

    doomgpu_pixel_pll pixel_pll (
        .refclk (CLOCK_50),
        .reset  (pixel_pll_reset),
        .outclk (pixel_clk_25),
        .locked (pixel_pll_locked)
    );

    // The ADV7123 samples RGB/control using the forwarded pixel clock.
    assign VGA_CLK = pixel_clk_25;
    assign VGA_R = pixel_pll_locked ? vga_r_internal : 8'h00;
    assign VGA_G = pixel_pll_locked ? vga_g_internal : 8'h00;
    assign VGA_B = pixel_pll_locked ? vga_b_internal : 8'h00;
    assign VGA_HS = pixel_pll_locked ? vga_hs_internal : 1'b1;
    assign VGA_VS = pixel_pll_locked ? vga_vs_internal : 1'b1;
    assign VGA_BLANK_N = pixel_pll_locked && vga_blank_n_internal;
    assign VGA_SYNC_N = pixel_pll_locked ? vga_sync_n_internal : 1'b0;

    soc_system hps_soc (
        .clk_clk                                      (CLOCK_50),
        .reset_reset_n                                (1'b1),
        .pixel_clk_clk                                (pixel_clk_25),

        .hps_0_f2h_cold_reset_req_reset_n             (1'b1),
        .hps_0_f2h_debug_reset_req_reset_n            (1'b1),
        .hps_0_f2h_warm_reset_req_reset_n             (1'b1),
        .hps_0_f2h_stm_hw_events_stm_hwevents         (28'b0),

        .memory_mem_a                                 (HPS_DDR3_ADDR),
        .memory_mem_ba                                (HPS_DDR3_BA),
        .memory_mem_ck                                (HPS_DDR3_CK_P),
        .memory_mem_ck_n                              (HPS_DDR3_CK_N),
        .memory_mem_cke                               (HPS_DDR3_CKE),
        .memory_mem_cs_n                              (HPS_DDR3_CS_N),
        .memory_mem_ras_n                             (HPS_DDR3_RAS_N),
        .memory_mem_cas_n                             (HPS_DDR3_CAS_N),
        .memory_mem_we_n                              (HPS_DDR3_WE_N),
        .memory_mem_reset_n                           (HPS_DDR3_RESET_N),
        .memory_mem_dq                                (HPS_DDR3_DQ),
        .memory_mem_dqs                               (HPS_DDR3_DQS_P),
        .memory_mem_dqs_n                             (HPS_DDR3_DQS_N),
        .memory_mem_odt                               (HPS_DDR3_ODT),
        .memory_mem_dm                                (HPS_DDR3_DM),
        .memory_oct_rzqin                             (HPS_DDR3_RZQ),

        .hps_0_hps_io_hps_io_emac1_inst_TX_CLK       (HPS_ENET_GTX_CLK),
        .hps_0_hps_io_hps_io_emac1_inst_TXD0         (HPS_ENET_TX_DATA[0]),
        .hps_0_hps_io_hps_io_emac1_inst_TXD1         (HPS_ENET_TX_DATA[1]),
        .hps_0_hps_io_hps_io_emac1_inst_TXD2         (HPS_ENET_TX_DATA[2]),
        .hps_0_hps_io_hps_io_emac1_inst_TXD3         (HPS_ENET_TX_DATA[3]),
        .hps_0_hps_io_hps_io_emac1_inst_RXD0         (HPS_ENET_RX_DATA[0]),
        .hps_0_hps_io_hps_io_emac1_inst_RXD1         (HPS_ENET_RX_DATA[1]),
        .hps_0_hps_io_hps_io_emac1_inst_RXD2         (HPS_ENET_RX_DATA[2]),
        .hps_0_hps_io_hps_io_emac1_inst_RXD3         (HPS_ENET_RX_DATA[3]),
        .hps_0_hps_io_hps_io_emac1_inst_MDIO         (HPS_ENET_MDIO),
        .hps_0_hps_io_hps_io_emac1_inst_MDC          (HPS_ENET_MDC),
        .hps_0_hps_io_hps_io_emac1_inst_RX_CTL       (HPS_ENET_RX_DV),
        .hps_0_hps_io_hps_io_emac1_inst_TX_CTL       (HPS_ENET_TX_EN),
        .hps_0_hps_io_hps_io_emac1_inst_RX_CLK       (HPS_ENET_RX_CLK),

        .hps_0_hps_io_hps_io_qspi_inst_IO0           (HPS_FLASH_DATA[0]),
        .hps_0_hps_io_hps_io_qspi_inst_IO1           (HPS_FLASH_DATA[1]),
        .hps_0_hps_io_hps_io_qspi_inst_IO2           (HPS_FLASH_DATA[2]),
        .hps_0_hps_io_hps_io_qspi_inst_IO3           (HPS_FLASH_DATA[3]),
        .hps_0_hps_io_hps_io_qspi_inst_SS0           (HPS_FLASH_NCSO),
        .hps_0_hps_io_hps_io_qspi_inst_CLK           (HPS_FLASH_DCLK),

        .hps_0_hps_io_hps_io_sdio_inst_CMD           (HPS_SD_CMD),
        .hps_0_hps_io_hps_io_sdio_inst_D0            (HPS_SD_DATA[0]),
        .hps_0_hps_io_hps_io_sdio_inst_D1            (HPS_SD_DATA[1]),
        .hps_0_hps_io_hps_io_sdio_inst_D2            (HPS_SD_DATA[2]),
        .hps_0_hps_io_hps_io_sdio_inst_D3            (HPS_SD_DATA[3]),
        .hps_0_hps_io_hps_io_sdio_inst_CLK           (HPS_SD_CLK),

        .hps_0_hps_io_hps_io_usb1_inst_D0            (HPS_USB_DATA[0]),
        .hps_0_hps_io_hps_io_usb1_inst_D1            (HPS_USB_DATA[1]),
        .hps_0_hps_io_hps_io_usb1_inst_D2            (HPS_USB_DATA[2]),
        .hps_0_hps_io_hps_io_usb1_inst_D3            (HPS_USB_DATA[3]),
        .hps_0_hps_io_hps_io_usb1_inst_D4            (HPS_USB_DATA[4]),
        .hps_0_hps_io_hps_io_usb1_inst_D5            (HPS_USB_DATA[5]),
        .hps_0_hps_io_hps_io_usb1_inst_D6            (HPS_USB_DATA[6]),
        .hps_0_hps_io_hps_io_usb1_inst_D7            (HPS_USB_DATA[7]),
        .hps_0_hps_io_hps_io_usb1_inst_CLK           (HPS_USB_CLKOUT),
        .hps_0_hps_io_hps_io_usb1_inst_STP           (HPS_USB_STP),
        .hps_0_hps_io_hps_io_usb1_inst_DIR           (HPS_USB_DIR),
        .hps_0_hps_io_hps_io_usb1_inst_NXT           (HPS_USB_NXT),

        .hps_0_hps_io_hps_io_spim1_inst_CLK          (HPS_SPIM_CLK),
        .hps_0_hps_io_hps_io_spim1_inst_MOSI         (HPS_SPIM_MOSI),
        .hps_0_hps_io_hps_io_spim1_inst_MISO         (HPS_SPIM_MISO),
        .hps_0_hps_io_hps_io_spim1_inst_SS0          (HPS_SPIM_SS),
        .hps_0_hps_io_hps_io_uart0_inst_RX           (HPS_UART_RX),
        .hps_0_hps_io_hps_io_uart0_inst_TX           (HPS_UART_TX),
        .hps_0_hps_io_hps_io_i2c0_inst_SDA           (HPS_I2C1_SDAT),
        .hps_0_hps_io_hps_io_i2c0_inst_SCL           (HPS_I2C1_SCLK),
        .hps_0_hps_io_hps_io_i2c1_inst_SDA           (HPS_I2C2_SDAT),
        .hps_0_hps_io_hps_io_i2c1_inst_SCL           (HPS_I2C2_SCLK),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO09        (HPS_CONV_USB_N),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO35        (HPS_ENET_INT_N),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO40        (HPS_LTC_GPIO),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO48        (HPS_I2C_CONTROL),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO53        (HPS_LED),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO54        (HPS_KEY),
        .hps_0_hps_io_hps_io_gpio_inst_GPIO61        (HPS_GSENSOR_INT),

        .vga_red                                     (vga_r_internal),
        .vga_green                                   (vga_g_internal),
        .vga_blue                                    (vga_b_internal),
        .vga_hsync                                   (vga_hs_internal),
        .vga_vsync                                   (vga_vs_internal),
        .vga_blank_n                                 (vga_blank_n_internal),
        .vga_sync_n                                  (vga_sync_n_internal)
    );

endmodule
