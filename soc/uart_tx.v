// Simple UART transmitter (8N1).
//
// This is meant for debug prints from firmware on real hardware.
// - `valid` is a one-cycle pulse when `ready` is high.
// - `ready` is high when the transmitter is idle (can accept a new byte).
//
// We keep this intentionally small and "boring": no FIFO, no RX.
module uart_tx #(
  parameter integer CLK_HZ = 74250000,
  parameter integer BAUD = 115200
) (
  input        clk,
  input        resetn,
  input  [7:0] data,
  input        valid,
  output reg   ready,
  output       tx
);

  // Number of clk cycles per UART bit.
  // (Integer division is fine; the resulting baud error is small.)
  localparam integer CYCLES_PER_BIT = (CLK_HZ / BAUD);

  localparam [2:0] S_IDLE  = 3'd0;
  localparam [2:0] S_START = 3'd1;
  localparam [2:0] S_DATA  = 3'd2;
  localparam [2:0] S_STOP  = 3'd3;

  reg [2:0] state;
  reg [15:0] cycle_cnt;
  reg [2:0] bit_cnt;
  reg [7:0] data_latch;
  reg tx_reg;

  assign tx = tx_reg;

  always @(posedge clk) begin
    if (!resetn) begin
      state <= S_IDLE;
      cycle_cnt <= 16'd0;
      bit_cnt <= 3'd0;
      data_latch <= 8'h00;
      tx_reg <= 1'b1;
      ready <= 1'b0;
    end else begin
      // Default.
      ready <= (state == S_IDLE);

      case (state)
        S_IDLE: begin
          tx_reg <= 1'b1;
          cycle_cnt <= 16'd0;
          bit_cnt <= 3'd0;
          if (valid) begin
            data_latch <= data;
            state <= S_START;
          end
        end

        S_START: begin
          tx_reg <= 1'b0;
          if (cycle_cnt == CYCLES_PER_BIT - 1) begin
            cycle_cnt <= 16'd0;
            state <= S_DATA;
          end else begin
            cycle_cnt <= cycle_cnt + 16'd1;
          end
        end

        S_DATA: begin
          tx_reg <= data_latch[bit_cnt];
          if (cycle_cnt == CYCLES_PER_BIT - 1) begin
            cycle_cnt <= 16'd0;
            if (bit_cnt == 3'd7) begin
              bit_cnt <= 3'd0;
              state <= S_STOP;
            end else begin
              bit_cnt <= bit_cnt + 3'd1;
            end
          end else begin
            cycle_cnt <= cycle_cnt + 16'd1;
          end
        end

        S_STOP: begin
          tx_reg <= 1'b1;
          if (cycle_cnt == CYCLES_PER_BIT - 1) begin
            cycle_cnt <= 16'd0;
            state <= S_IDLE;
          end else begin
            cycle_cnt <= cycle_cnt + 16'd1;
          end
        end

        default: begin
          state <= S_IDLE;
        end
      endcase
    end
  end

endmodule

