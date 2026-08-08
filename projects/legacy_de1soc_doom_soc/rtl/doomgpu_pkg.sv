package doomgpu_pkg;
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [31:0] DOOMGPU_DEVICE_ID   = 32'h4447_5055;
    localparam logic [31:0] DOOMGPU_ABI_VERSION = 32'h0001_0000;
    localparam int unsigned DOOMGPU_COMMAND_WORDS = 16;
    localparam int unsigned DOOMGPU_COMMAND_BITS  = 512;
    localparam int unsigned DOOMGPU_FRAME_WIDTH   = 320;
    localparam int unsigned DOOMGPU_FRAME_HEIGHT  = 200;
    localparam int unsigned DOOMGPU_FRAME_PIXELS  = 64_000;

    localparam logic [7:0] CMD_FLAG_DST_BACK_BUFFER  = 8'h01;
    localparam logic [7:0] CMD_FLAG_TRANSPARENT_ZERO = 8'h02;
    localparam logic [7:0] CMD_FLAG_IRQ_ON_COMPLETE  = 8'h04;

    localparam logic [31:0] FEATURE_COMMAND_RING      = 32'h0000_0001;
    localparam logic [31:0] FEATURE_CLEAR             = 32'h0000_0002;
    localparam logic [31:0] FEATURE_FILL_RECT         = 32'h0000_0004;
    localparam logic [31:0] FEATURE_FENCE             = 32'h0000_0008;
    localparam logic [31:0] FEATURE_COPY_RECT         = 32'h0000_0010;
    localparam logic [31:0] FEATURE_DRAW_COLUMN       = 32'h0000_0020;
    localparam logic [31:0] FEATURE_TRANSLATED_COLUMN = 32'h0000_0040;
    localparam logic [31:0] FEATURE_FUZZ_COLUMN       = 32'h0000_0080;
    localparam logic [31:0] FEATURE_DRAW_SPAN         = 32'h0000_0100;
    localparam logic [31:0] FEATURE_PALETTE           = 32'h0000_0200;
    localparam logic [31:0] FEATURE_VBLANK_SWAP       = 32'h0000_0400;
    localparam logic [31:0] FEATURE_IRQ               = 32'h0000_0800;
    localparam logic [31:0] FEATURE_DDR_DMA           = 32'h0000_1000;
    localparam logic [31:0] FEATURE_DIRECT_COMMAND    = 32'h0000_2000;

    localparam int unsigned DMA_BOUNDS_ZERO_LENGTH_BIT          = 0;
    localparam int unsigned DMA_BOUNDS_OFFSET_OVERFLOW_BIT      = 1;
    localparam int unsigned DMA_BOUNDS_OUTSIDE_ARENA_BIT        = 2;
    localparam int unsigned DMA_BOUNDS_BASE_OVERFLOW_BIT        = 3;
    localparam int unsigned DMA_BOUNDS_LAST_OVERFLOW_BIT        = 4;
    localparam int unsigned DMA_BOUNDS_ADDRESS_MISALIGNED_BIT   = 5;
    localparam int unsigned DMA_BOUNDS_LENGTH_MISALIGNED_BIT    = 6;
    localparam int unsigned DMA_BOUNDS_CROSSES_4K_BIT           = 7;

    localparam logic [9:0] CSR_WORD_ID              = 10'h000;
    localparam logic [9:0] CSR_WORD_VERSION         = 10'h001;
    localparam logic [9:0] CSR_WORD_FEATURES        = 10'h002;
    localparam logic [9:0] CSR_WORD_STATUS          = 10'h003;
    localparam logic [9:0] CSR_WORD_CONTROL         = 10'h004;
    localparam logic [9:0] CSR_WORD_IRQ_STATUS      = 10'h005;
    localparam logic [9:0] CSR_WORD_IRQ_ENABLE      = 10'h006;
    localparam logic [9:0] CSR_WORD_ERROR           = 10'h007;
    localparam logic [9:0] CSR_WORD_ARENA_BASE      = 10'h008;
    localparam logic [9:0] CSR_WORD_ARENA_SIZE      = 10'h009;
    localparam logic [9:0] CSR_WORD_RING_OFFSET     = 10'h00a;
    localparam logic [9:0] CSR_WORD_RING_SIZE       = 10'h00b;
    localparam logic [9:0] CSR_WORD_RING_TAIL       = 10'h00c;
    localparam logic [9:0] CSR_WORD_RING_HEAD       = 10'h00d;
    localparam logic [9:0] CSR_WORD_FRONT_OFFSET    = 10'h00e;
    localparam logic [9:0] CSR_WORD_BACK_OFFSET     = 10'h00f;
    localparam logic [9:0] CSR_WORD_STRIDE          = 10'h010;
    localparam logic [9:0] CSR_WORD_SCAN_FORMAT     = 10'h011;
    localparam logic [9:0] CSR_WORD_VBLANK_COUNT    = 10'h012;
    localparam logic [9:0] CSR_WORD_UNDERFLOW_COUNT = 10'h013;
    localparam logic [9:0] CSR_WORD_COMPLETED_FENCE = 10'h014;
    localparam logic [9:0] CSR_WORD_COMMAND_COUNT   = 10'h015;
    localparam logic [9:0] CSR_WORD_PIXEL_COUNT     = 10'h016;
    localparam logic [9:0] CSR_WORD_BUILD_ID        = 10'h017;
    localparam logic [9:0] CSR_WORD_PALETTE_INDEX   = 10'h018;
    localparam logic [9:0] CSR_WORD_PALETTE_DATA    = 10'h019;
    localparam logic [9:0] CSR_WORD_DIRECT_CMD      = 10'h01a;

    localparam logic [31:0] STATUS_BUSY         = 32'h0000_0001;
    localparam logic [31:0] STATUS_HALTED       = 32'h0000_0002;
    localparam logic [31:0] STATUS_FLIP_PENDING = 32'h0000_0004;
    localparam logic [31:0] STATUS_VBLANK       = 32'h0000_0008;

    localparam logic [31:0] CONTROL_RUN         = 32'h0000_0001;
    localparam logic [31:0] CONTROL_SOFT_RESET  = 32'h0000_0002;
    localparam logic [31:0] CONTROL_CLEAR_ERROR = 32'h0000_0004;
    localparam logic [31:0] CONTROL_DOORBELL    = 32'h0000_0008;

    localparam logic [31:0] IRQ_FENCE     = 32'h0000_0001;
    localparam logic [31:0] IRQ_VBLANK    = 32'h0000_0002;
    localparam logic [31:0] IRQ_ERROR     = 32'h0000_0004;
    localparam logic [31:0] IRQ_UNDERFLOW = 32'h0000_0008;

    typedef enum logic [7:0] {
        OP_NOP                    = 8'h00,
        OP_CLEAR                  = 8'h01,
        OP_FILL_RECT              = 8'h02,
        OP_COPY_RECT              = 8'h03,
        OP_DRAW_COLUMN            = 8'h04,
        OP_DRAW_COLUMN_TRANSLATED = 8'h05,
        OP_DRAW_COLUMN_FUZZ       = 8'h06,
        OP_DRAW_SPAN              = 8'h07,
        OP_SET_PALETTE            = 8'h08,
        OP_FENCE                  = 8'h09,
        OP_END_FRAME              = 8'h0a
    } doomgpu_opcode_t;

    typedef enum logic [7:0] {
        ERR_NONE          = 8'h00,
        ERR_BAD_OPCODE    = 8'h01,
        ERR_BAD_RESERVED  = 8'h02,
        ERR_BAD_DIMENSION = 8'h03,
        ERR_DMA_BOUNDS    = 8'h04,
        ERR_RING_STATE    = 8'h05,
        ERR_UNDERFLOW     = 8'h06,
        ERR_BAD_FLAGS     = 8'h07
    } doomgpu_error_t;

    function automatic logic [31:0] cmd_word(
        input logic [DOOMGPU_COMMAND_BITS-1:0] packet,
        input int unsigned index
    );
        cmd_word = packet[index * 32 +: 32];
    endfunction

    function automatic logic [15:0] packed_x(input logic [31:0] xy);
        packed_x = xy[15:0];
    endfunction

    function automatic logic [15:0] packed_y(input logic [31:0] xy);
        packed_y = xy[31:16];
    endfunction

    function automatic logic unused_command_words_nonzero(
        input logic [DOOMGPU_COMMAND_BITS-1:0] packet,
        input logic [DOOMGPU_COMMAND_WORDS-1:0] used_words
    );
        logic result;
        result = 1'b0;
        for (int unsigned index = 0;
             index < DOOMGPU_COMMAND_WORDS;
             index = index + 1) begin
            if (!used_words[index] && (cmd_word(packet, index) != 32'h0))
                result = 1'b1;
        end
        return result;
    endfunction
endpackage
