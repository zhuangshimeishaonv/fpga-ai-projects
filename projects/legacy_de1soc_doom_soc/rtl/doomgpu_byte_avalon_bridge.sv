// One-outstanding-request bridge from the Doom GPU byte port to a
// 128-bit, byte-addressed Avalon-MM master.
//
// REQUEST_ADDRESS_IS_OFFSET == 1:
//   byte_request_address is an arena-relative byte offset.  arena_base is
//   added after the request has passed doomgpu_dma_bounds.
// REQUEST_ADDRESS_IS_OFFSET == 0:
//   byte_request_address is an absolute byte address.  Addresses below
//   arena_base or outside [arena_base, arena_base + arena_size) are rejected.
//
// avm_address uses Avalon-MM byte-addressed master semantics.  Each transfer
// is a naturally aligned 16-byte beat address; avm_byteenable selects exactly
// one of its sixteen byte lanes.  Platform Designer may adapt this master to
// the HPS F2SDRAM slave's native address units.
module doomgpu_byte_avalon_bridge #(
    parameter bit REQUEST_ADDRESS_IS_OFFSET = 1'b1,
    parameter bit ENFORCE_4K_BOUNDARY       = 1'b1,
    parameter bit CHECK_AVM_READ_RESPONSE   = 1'b0
) (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [31:0]  arena_base,
    input  logic [31:0]  arena_size,

    input  logic         byte_request_valid,
    output logic         byte_request_ready,
    input  logic         byte_request_write,
    input  logic [31:0]  byte_request_address,
    input  logic [7:0]   byte_request_wdata,

    output logic         byte_response_valid,
    input  logic         byte_response_ready,
    output logic [7:0]   byte_response_rdata,
    output logic         byte_response_error,
    output logic [7:0]   byte_response_bounds_flags,

    output logic [31:0]  avm_address,
    output logic         avm_read,
    output logic         avm_write,
    output logic [7:0]   avm_burstcount,
    output logic [15:0]  avm_byteenable,
    output logic [127:0] avm_writedata,
    input  logic         avm_waitrequest,
    input  logic [127:0] avm_readdata,
    input  logic         avm_readdatavalid,
    input  logic [1:0]   avm_response
);
    timeunit 1ns;
    timeprecision 1ps;

    typedef enum logic [1:0] {
        STATE_IDLE,
        STATE_ISSUE,
        STATE_READ_RESPONSE,
        STATE_BYTE_RESPONSE
    } bridge_state_t;

    bridge_state_t state;

    logic [31:0] pending_arena_base;
    logic [31:0] pending_arena_size;
    logic [31:0] pending_request_offset;
    logic        pending_absolute_underflow;
    logic        pending_write;
    logic [7:0]  pending_wdata;
    logic [3:0]  pending_read_lane;

    logic [31:0] bounds_physical_address;
    logic        bounds_request_allowed_raw;
    logic [7:0]  bounds_error_flags_raw;
    logic        bounds_request_allowed;
    logic [7:0]  bounds_error_flags;

    logic [7:0] response_rdata_reg;
    logic       response_error_reg;
    logic [7:0] response_bounds_flags_reg;

    doomgpu_dma_bounds #(
        .ADDRESS_ALIGNMENT(1),
        .LENGTH_ALIGNMENT(1)
    ) bounds_checker (
        .arena_base(pending_arena_base),
        .arena_size(pending_arena_size),
        .request_offset(pending_request_offset),
        .request_length(32'd1),
        .request_valid(state == STATE_ISSUE),
        .enforce_4k_boundary(ENFORCE_4K_BOUNDARY),
        .physical_address(bounds_physical_address),
        .last_address(),
        .error(),
        .request_allowed(bounds_request_allowed_raw),
        .error_flags(bounds_error_flags_raw)
    );

    // For absolute-address mode, subtraction below arena_base wraps.  Map
    // that condition to the existing OUTSIDE_ARENA diagnostic bit (bit 2)
    // and include it in the exact gate that controls both Avalon commands.
    always_comb begin
        bounds_error_flags = bounds_error_flags_raw;
        if (pending_absolute_underflow)
            bounds_error_flags[2] = 1'b1;

        bounds_request_allowed = bounds_request_allowed_raw &&
                                 !pending_absolute_underflow;
    end

    assign byte_request_ready = reset_n && (state == STATE_IDLE);

    assign byte_response_valid = (state == STATE_BYTE_RESPONSE);
    assign byte_response_rdata = response_rdata_reg;
    assign byte_response_error = response_error_reg;
    assign byte_response_bounds_flags = response_bounds_flags_reg;

    // The bounds checker is deliberately in the final command gate.  An
    // invalid request can therefore produce a byte-side error response, but
    // can never pulse read or write toward DDR.
    assign avm_read = (state == STATE_ISSUE) &&
                      bounds_request_allowed && !pending_write;
    assign avm_write = (state == STATE_ISSUE) &&
                       bounds_request_allowed && pending_write;
    assign avm_address = {bounds_physical_address[31:4], 4'b0000};
    assign avm_burstcount = 8'd1;

    always_comb begin
        avm_byteenable = 16'h0000;
        avm_writedata = 128'd0;
        if (bounds_request_allowed) begin
            avm_byteenable[bounds_physical_address[3:0]] = 1'b1;
            avm_writedata[(bounds_physical_address[3:0] * 8) +: 8] =
                pending_wdata;
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= STATE_IDLE;
            pending_arena_base <= 32'd0;
            pending_arena_size <= 32'd0;
            pending_request_offset <= 32'd0;
            pending_absolute_underflow <= 1'b0;
            pending_write <= 1'b0;
            pending_wdata <= 8'd0;
            pending_read_lane <= 4'd0;
            response_rdata_reg <= 8'd0;
            response_error_reg <= 1'b0;
            response_bounds_flags_reg <= 8'd0;
        end else begin
            case (state)
                STATE_IDLE: begin
                    if (byte_request_valid) begin
                        pending_arena_base <= arena_base;
                        pending_arena_size <= arena_size;
                        pending_write <= byte_request_write;
                        pending_wdata <= byte_request_wdata;

                        if (REQUEST_ADDRESS_IS_OFFSET) begin
                            pending_request_offset <= byte_request_address;
                            pending_absolute_underflow <= 1'b0;
                        end else begin
                            pending_request_offset <=
                                byte_request_address - arena_base;
                            pending_absolute_underflow <=
                                (byte_request_address < arena_base);
                        end
                        state <= STATE_ISSUE;
                    end
                end

                STATE_ISSUE: begin
                    if (!bounds_request_allowed) begin
                        response_rdata_reg <= 8'd0;
                        response_error_reg <= 1'b1;
                        response_bounds_flags_reg <= bounds_error_flags;
                        state <= STATE_BYTE_RESPONSE;
                    end else if (!avm_waitrequest) begin
                        if (pending_write) begin
                            // The HPS F2SDRAM port has no required write-
                            // response channel.  Acceptance is completion.
                            response_rdata_reg <= 8'd0;
                            response_error_reg <= 1'b0;
                            response_bounds_flags_reg <= 8'd0;
                            state <= STATE_BYTE_RESPONSE;
                        end else if (avm_readdatavalid) begin
                            // Permit a zero-latency Avalon read responder.
                            response_rdata_reg <=
                                avm_readdata[(bounds_physical_address[3:0] * 8) +: 8];
                            response_error_reg <= CHECK_AVM_READ_RESPONSE &&
                                                  (avm_response != 2'b00);
                            response_bounds_flags_reg <= 8'd0;
                            state <= STATE_BYTE_RESPONSE;
                        end else begin
                            pending_read_lane <=
                                bounds_physical_address[3:0];
                            state <= STATE_READ_RESPONSE;
                        end
                    end
                end

                STATE_READ_RESPONSE: begin
                    if (avm_readdatavalid) begin
                        response_rdata_reg <=
                            avm_readdata[(pending_read_lane * 8) +: 8];
                        response_error_reg <= CHECK_AVM_READ_RESPONSE &&
                                              (avm_response != 2'b00);
                        response_bounds_flags_reg <= 8'd0;
                        state <= STATE_BYTE_RESPONSE;
                    end
                end

                STATE_BYTE_RESPONSE: begin
                    if (byte_response_ready)
                        state <= STATE_IDLE;
                end

                default: state <= STATE_IDLE;
            endcase
        end
    end
endmodule
