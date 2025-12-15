module chip8_top(
  input clk,
  input reset,
  input [15:0] key_state,
  input vblank,
  output key_wait,
  output [3:0] key_wait_reg
);

  wire [11:0] mem_addr;
  wire [7:0] mem_read;
  wire [7:0] mem_write;
  wire mem_we;
  wire disp_clear;
  wire disp_draw_we;
  wire [5:0] disp_draw_x;
  wire [4:0] disp_draw_y;
  wire [7:0] disp_draw_byte;
  wire disp_draw_collision;
  wire [63:0] disp_row_read;

  cpu u_cpu(
    .clk(clk),
    .reset(reset),
    .key_state(key_state),
    .vblank(vblank),
    .mem_read(mem_read),
    .mem_addr(mem_addr),
    .mem_we(mem_we),
    .mem_write(mem_write),
    .disp_clear(disp_clear),
    .disp_draw_we(disp_draw_we),
    .disp_draw_x(disp_draw_x),
    .disp_draw_y(disp_draw_y),
    .disp_draw_byte(disp_draw_byte),
    .disp_draw_collision(disp_draw_collision),
    .disp_row_read(disp_row_read),
    .key_wait(key_wait),
    .key_wait_reg(key_wait_reg)
  );

  chip8_memory u_mem (
    .clk(clk),
    .addr(mem_addr),
    .dout(mem_read),
    .we(mem_we),
    .din(mem_write)
  );

  chip8_display u_display (
    .clk(clk),
    .clear(disp_clear),
    .draw_we(disp_draw_we),
    .draw_x(disp_draw_x),
    .draw_y(disp_draw_y),
    .draw_byte(disp_draw_byte),
    .draw_collision(disp_draw_collision),
    .row_read(disp_row_read),
    .read_x(6'd0),
    .read_y(5'd0),
    .read_pixel()
  );

endmodule
